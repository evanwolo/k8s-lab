#!/usr/bin/env bash
# Bash 3.2+ (including macOS). Keep Kubernetes operations in a private kubeconfig.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STATE="$ROOT/.lab"
export PATH="$STATE/bin:$PATH"
CLUSTER=security-lab
OWNER=io.k8s-lab.owner=security-lab
NODE_IMAGE=kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed
export KIND_EXPERIMENTAL_PROVIDER=docker

die() { printf '%s\n' "$*" >&2; exit 1; }
k() {
    test -s "$STATE/kubeconfig" || die "Run: bash lab.sh setup"
    kubectl --kubeconfig "$STATE/kubeconfig" --context "kind-$CLUSTER" --namespace "$CLUSTER" "$@"
}
preflight() {
    case "$(uname -s)/$(uname -m)" in
        Linux/x86_64|Linux/aarch64|Linux/arm64|Darwin/x86_64|Darwin/arm64) ;;
        *) die "Use Bash on Linux/WSL2 or macOS, on amd64 or arm64." ;;
    esac
    for tool in docker kind kubectl curl; do
        command -v "$tool" >/dev/null || die "Missing $tool. See RUNBOOK.md setup."
    done
    docker info >/dev/null || die "Start Docker and enable Linux containers/WSL integration."
    test "$(docker info --format '{{.OSType}}')" = linux || die "Switch Docker to Linux containers."
    test "$(docker info --format '{{.CgroupVersion}}')" = 2 || die "This lab requires cgroup v2 in the Docker engine."
    case "$(docker info --format '{{json .SecurityOptions}}')" in
        *rootless*) die "Use a rootful Docker engine for this lab's kind/Calico path." ;;
    esac
    case "$(kind version)" in 'kind v0.33.0 '*) ;; *) die "Install kind v0.33.0 for the pinned node image." ;; esac
    case "$(kubectl version --client -o json)" in
        *'"minor": "35"'*|*'"minor": "36"'*|*'"minor": "37"'*) ;;
        *) die "Use kubectl v1.35-v1.37 (v1.36.4 recommended)." ;;
    esac
    test "$(docker info --format '{{.NCPU}}')" -ge 4 || die "Allocate at least 4 CPUs to Docker."
    test "$(docker info --format '{{.MemTotal}}')" -ge 6442450944 || die "Allocate at least 6 GiB RAM to Docker (8 GiB recommended)."
    printf 'Preflight passed: %s; %s\n' "$(kind version)" "$(docker info --format '{{.OSType}}/{{.Architecture}} cgroup={{.CgroupVersion}}')"
}
check_owner() {
    test -s "$STATE/cluster-id" || die "Cluster exists without lab ownership. Do not delete it blindly. See RUNBOOK.md troubleshooting."
    test "$(docker inspect "$CLUSTER-control-plane" --format '{{.Id}}')" = "$(cat "$STATE/cluster-id")" || die "Cluster identity changed; refusing to use/delete it."
}
setup() {
    preflight
    mkdir -p "$STATE"
    if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
        check_owner
        printf 'Resuming setup of this folder\047s existing cluster.\n'
    else
        kind create cluster --name "$CLUSTER" --image "$NODE_IMAGE" --config "$ROOT/kind-config.yaml" --kubeconfig "$STATE/kubeconfig" --wait 180s
        docker inspect "$CLUSTER-control-plane" --format '{{.Id}}' > "$STATE/cluster-id"
    fi
    k apply --server-side -k "$ROOT/cni"
    k -n kube-system rollout status daemonset/calico-node --timeout=300s
    k -n kube-system rollout status deployment/calico-kube-controllers --timeout=300s
    k wait --for=condition=Ready nodes --all --timeout=300s
    k -n kube-system rollout status deployment/coredns --timeout=180s
    k create namespace "$CLUSTER" --dry-run=client -o yaml | k apply -f -
    docker build -t security-lab:1.0 "$ROOT"
    for image in alpine:3.21 nginx:alpine postgres:16 busybox:1.36; do docker pull "$image"; done
    kind load docker-image security-lab:1.0 postgres:16 busybox:1.36 --name "$CLUSTER"
    for name in lab-client lab-probe; do
        image=busybox:1.36
        test "$name" != lab-probe || image=security-lab:1.0
        k run "$name" --image="$image" --image-pull-policy=Never --restart=Never --dry-run=client -o yaml -- sleep infinity | k apply -f -
        k wait --for=condition=Ready "pod/$name" --timeout=120s
    done
    k get nodes
    k get storageclass
    printf 'Setup complete. Continue with RUNBOOK.md section 1.\n'
}
cleanup() {
    if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
        check_owner
        kind delete cluster --name "$CLUSTER" --kubeconfig "$STATE/kubeconfig"
    fi
    ids=$(docker ps -aq --filter "label=$OWNER")
    if test -n "$ids"; then docker rm -f $ids; fi
    if test "$(docker network ls -q --filter "label=$OWNER")" != ''; then
        docker network rm security-lab-net
    fi
    rm -f "$STATE/cluster-id" "$STATE/kubeconfig"
    printf 'Removed this lab cluster, its data, and labeled demo containers/network. Images retained.\n'
}
case "${1:-help}" in
    preflight) preflight ;;
    setup) setup ;;
    kubectl) shift; k "$@" ;;
    cleanup) cleanup ;;
    *) printf 'Usage: bash lab.sh {preflight|setup|kubectl <args...>|cleanup}\n' ;;
esac
