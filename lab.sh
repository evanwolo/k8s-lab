#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${ROOT_DIR}"
export KIND_EXPERIMENTAL_PROVIDER=docker

LAB_DIR=".lab"
BIN_DIR="${LAB_DIR}/bin"
KIND_BIN="${BIN_DIR}/kind"
KUBECTL_BIN="${BIN_DIR}/kubectl"
KUBECONFIG_FILE="${LAB_DIR}/kubeconfig"
CLUSTER_ID_FILE="${LAB_DIR}/cluster-id"
SETUP_STATUS_FILE="${LAB_DIR}/setup-status"

CLUSTER_NAME="${LAB_CLUSTER_NAME:-security-lab}"
NAMESPACE="${LAB_NAMESPACE:-security-lab}"
OWNER_LABEL="io.k8s-lab.owner=security-lab"
EXPECTED_KIND_VERSION="v0.33.0"
NODE_IMAGE="kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed"
APP_IMAGE="${LAB_APP_IMAGE:-security-lab:1.0}"
FULL_MODE="${LAB_FULL:-0}"

log() {
  printf '[lab] %s\n' "$*"
}

die() {
  printf '[lab] ERROR: %s\n' "$*" >&2
  exit 1
}

k() {
  "${KUBECTL_BIN}" --kubeconfig "${KUBECONFIG_FILE}" "$@"
}

preflight() {
  log "Running preflight checks..."

  case "$(uname -s)" in
    Linux|Darwin) ;;
    *) die "Unsupported OS: $(uname -s). Use Linux, macOS, or WSL2 Ubuntu." ;;
  esac

  command -v docker >/dev/null 2>&1 || die "docker not found in PATH."
  docker info >/dev/null 2>&1 || die "Docker Engine is not running or not reachable."
  [ "$(docker info --format '{{.OSType}}')" = linux ] || die "Switch Docker to Linux containers."

  [ -x "${KIND_BIN}" ] || die "Missing ${KIND_BIN}. Run Section 0.1 first."
  [ -x "${KUBECTL_BIN}" ] || die "Missing ${KUBECTL_BIN}. Run Section 0.1 first."

  local kind_ver
  kind_ver=$("${KIND_BIN}" version | awk '{print $2}')
  if [ "${kind_ver}" != "${EXPECTED_KIND_VERSION}" ]; then
    die "Expected kind ${EXPECTED_KIND_VERSION}, found ${kind_ver}."
  fi

  local required_file
  for required_file in kind-config.yaml cni/kustomization.yaml cni/calico-node.yaml Dockerfile app.py requirements.txt k8s/deployment.yaml k8s/deployment-hardened.yaml; do
    [ -s "${required_file}" ] || die "Missing required lab file: ${required_file}."
  done

  local cgroup_ver ncpu mem_bytes
  cgroup_ver=$(docker info --format '{{.CgroupVersion}}' 2>/dev/null || echo "")
  [ "${cgroup_ver}" = "2" ] || die "Docker Engine must use cgroup v2 (found '${cgroup_ver}')."

  ncpu=$(docker info --format '{{.NCPU}}' 2>/dev/null || echo 0)
  [ "${ncpu}" -ge 4 ] || die "Need at least 4 CPUs allocated to Docker (found ${ncpu})."

  # 6 GiB configured in Docker Desktop typically reports ~5.8 GiB usable inside the VM
  mem_bytes=$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)
  if [ "${mem_bytes}" -lt 5800000000 ]; then
    die "Need at least 6 GiB RAM allocated to Docker (found ${mem_bytes} bytes)."
  fi

  log "Preflight OK (Docker cgroup v2, ${ncpu} CPUs)."
}

cluster_exists() {
  "${KIND_BIN}" get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"
}

check_cluster_owner() {
  [ -s "${CLUSTER_ID_FILE}" ] || die "Cluster '${CLUSTER_NAME}' exists without ${CLUSTER_ID_FILE}; refusing to modify an unidentified cluster."
  local actual_id
  actual_id=$(docker inspect "${CLUSTER_NAME}-control-plane" --format '{{.Id}}')
  [ "${actual_id}" = "$(cat "${CLUSTER_ID_FILE}")" ] || die "Cluster identity changed; refusing to modify or delete it."
}

cmd_setup() {
  preflight

  mkdir -p "${LAB_DIR}"

  if cluster_exists; then
    check_cluster_owner
    log "Cluster '${CLUSTER_NAME}' already exists; exporting kubeconfig and refreshing resources."
    "${KIND_BIN}" export kubeconfig --name "${CLUSTER_NAME}" --kubeconfig "${KUBECONFIG_FILE}"
  else
    [ -f "kind-config.yaml" ] || die "Missing kind-config.yaml in $(pwd)."
    log "Creating kind cluster '${CLUSTER_NAME}'..."
    "${KIND_BIN}" create cluster \
      --name "${CLUSTER_NAME}" \
      --image "${NODE_IMAGE}" \
      --config kind-config.yaml \
      --kubeconfig "${KUBECONFIG_FILE}"
    docker inspect "${CLUSTER_NAME}-control-plane" --format '{{.Id}}' > "${CLUSTER_ID_FILE}"
  fi

  log "Installing Calico CNI from cni/..."
  k apply --server-side -k cni
  k -n kube-system rollout status daemonset/calico-node --timeout=300s
  k -n kube-system rollout status deployment/calico-kube-controllers --timeout=300s

  log "Waiting for nodes and CoreDNS..."
  k wait --for=condition=Ready nodes --all --timeout=180s
  k -n kube-system rollout status deployment/coredns --timeout=180s

  log "Configuring namespace '${NAMESPACE}'..."
  k create namespace "${NAMESPACE}" --dry-run=client -o yaml | k apply -f -
  k config set-context --current --namespace="${NAMESPACE}" >/dev/null

  log "Pulling Docker demo images..."
  docker pull alpine:3.21
  docker pull nginx:alpine

  log "Building and loading ${APP_IMAGE}..."
  docker build -t "${APP_IMAGE}" .
  "${KIND_BIN}" load docker-image "${APP_IMAGE}" --name "${CLUSTER_NAME}"

  if [ "${FULL_MODE}" = "1" ]; then
    log "Full mode enabled: loading extra images and starting probe Pods..."
    docker pull postgres:16
    docker pull busybox:1.36
    "${KIND_BIN}" load docker-image postgres:16 busybox:1.36 --name "${CLUSTER_NAME}"

    k run lab-client --image=busybox:1.36 --restart=Never --dry-run=client -o yaml -- sleep infinity | k apply -f -
    k run lab-probe --image="${APP_IMAGE}" --restart=Never --dry-run=client -o yaml -- sleep infinity | k apply -f -
    k wait --for=condition=Ready pod/lab-client pod/lab-probe --timeout=120s
  fi

  log "Setup complete. Cluster '${CLUSTER_NAME}' is ready."
}

cmd_wait() {
  local elapsed=0 status
  while [ "${elapsed}" -lt 900 ]; do
    status=$(cat "${SETUP_STATUS_FILE}" 2>/dev/null || true)
    case "${status}" in
      ready)
        check_cluster_owner
        return
        ;;
      starting) sleep 2 ;;
      failed) die "Cluster setup failed. Check Section 0.2 output, fix the error, and rerun it." ;;
      *) die "Cluster setup has not started. Run Section 0.2 first." ;;
    esac
    elapsed=$((elapsed + 2))
  done
  die "Timed out waiting for cluster setup. Check Section 0.2 output."
}

cmd_kubectl() {
  [ -x "${KUBECTL_BIN}" ] || die "Missing ${KUBECTL_BIN}. Run Section 0.1 first."
  [ -f "${KUBECONFIG_FILE}" ] || die "Missing ${KUBECONFIG_FILE}. Run 'bash lab.sh setup' first."
  k "$@"
}

cmd_reset_container() {
  local name="${1:?Container name required}" owner
  if docker container inspect "${name}" >/dev/null 2>&1; then
    owner=$(docker container inspect "${name}" --format '{{index .Config.Labels "io.k8s-lab.owner"}}')
    [ "${owner}" = security-lab ] || die "Container '${name}' is not owned by this lab; refusing to remove it."
    docker rm -f "${name}" >/dev/null
  fi
}

cmd_demo_network() {
  local owner
  if docker network inspect security-lab-net >/dev/null 2>&1; then
    owner=$(docker network inspect security-lab-net --format '{{index .Labels "io.k8s-lab.owner"}}')
    [ "${owner}" = security-lab ] || die "Network 'security-lab-net' is not owned by this lab."
  else
    docker network create --label "${OWNER_LABEL}" security-lab-net
  fi
}

cmd_cleanup() {
  log "Cleaning up lab resources..."

  if cluster_exists; then
    check_cluster_owner
    log "Deleting kind cluster '${CLUSTER_NAME}'..."
    "${KIND_BIN}" delete cluster --name "${CLUSTER_NAME}" --kubeconfig "${KUBECONFIG_FILE}"
  fi

  local cids nids
  cids=$(docker ps -aq --filter "label=${OWNER_LABEL}" || true)
  if [ -n "${cids}" ]; then
    log "Removing lab Docker containers..."
    # shellcheck disable=SC2086
    docker rm -f ${cids} >/dev/null
  fi

  nids=$(docker network ls -q --filter "label=${OWNER_LABEL}" || true)
  if [ -n "${nids}" ]; then
    log "Removing lab Docker networks..."
    # shellcheck disable=SC2086
    docker network rm ${nids} >/dev/null
  fi

  rm -f "${KUBECONFIG_FILE}" "${CLUSTER_ID_FILE}" "${SETUP_STATUS_FILE}"
  log "Cleanup complete (cached binaries in ${BIN_DIR} preserved)."
}

usage() {
  cat <<EOF
Usage: bash lab.sh <command> [args...]

Commands:
  setup [--full]    Run preflight checks, boot kind cluster, and load images
  wait             Wait for background setup to finish
  kubectl [args]    Run pinned kubectl against .lab/kubeconfig
  reset-container  Remove a named lab-owned demo container before rerunning its cell
  demo-network     Create or reuse the lab-owned demo bridge network
  cleanup           Delete lab cluster, labeled containers/networks, and cluster state
EOF
}

case "${1:-}" in
  setup)
    shift
    if [ "${1:-}" = "--full" ]; then
      FULL_MODE="1"
    fi
    mkdir -p "${LAB_DIR}"
    printf 'starting\n' > "${SETUP_STATUS_FILE}"
    trap 'printf "failed\n" > "${SETUP_STATUS_FILE}"' EXIT
    cmd_setup
    printf 'ready\n' > "${SETUP_STATUS_FILE}"
    trap - EXIT
    ;;
  wait)
    cmd_wait
    ;;
  kubectl)
    shift
    cmd_kubectl "$@"
    ;;
  reset-container)
    shift
    cmd_reset_container "$@"
    ;;
  demo-network)
    cmd_demo_network
    ;;
  cleanup)
    cmd_cleanup
    ;;
  *)
    usage
    exit 1
    ;;
esac
