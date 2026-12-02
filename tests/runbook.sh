#!/usr/bin/env bash
# Rehearse the actual docker.md cells and check the resulting lab state.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

cells_dir=$(mktemp -d)
trap 'rm -rf "$cells_dir"' EXIT

awk -v dir="$cells_dir" '
  /^```bash/ {
    name=$0
    sub(/^.*"name":"/, "", name)
    sub(/".*$/, "", name)
    if (name !~ /^[a-z0-9-]+$/) exit 1
    print name > (dir "/order")
    file=dir "/" name ".sh"
    inside=1
    count++
    next
  }
  /^```/ { inside=0 }
  inside { print > file }
  END { if (count != 10) exit 1 }
' docker.md

k() { bash lab.sh kubectl "$@"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
expect() { [ "$1" = "$2" ] || fail "Expected '$2', got '$1'."; }

# Record unrelated containers so cleanup is checked against the starting state.
docker ps -a --format '{{.ID}}|{{.Label "io.k8s-lab.owner"}}|{{.Label "io.x-k8s.kind.cluster"}}' \
  | awk -F '|' -v cluster="${LAB_CLUSTER_NAME:-security-lab}" \
      '$2 != "security-lab" && $3 != cluster { print $1 }' > "$cells_dir/unrelated-containers"

setup_pid=
while IFS= read -r cell; do
  printf '\nRunning cell: %s\n' "$cell"
  if [ "$cell" = setup-cluster ]; then
    bash "$cells_dir/$cell.sh" &
    setup_pid=$!
    continue
  fi
  bash "$cells_dir/$cell.sh"
  case "$cell" in
    namespaces)
      expect "$(docker exec security-lab-demo cat /proc/1/comm)" sleep
      expect "$(docker exec security-lab-demo readlink /proc/1/ns/net)" \
        "$(docker run --rm --network container:security-lab-demo alpine:3.21 readlink /proc/self/ns/net)"
      ;;
    cgroups)
      for pair in memory.max=134217728 memory.swap.max=0 'cpu.max=50000 100000' pids.max=64; do
        expect "$(docker exec security-lab-demo cat "/sys/fs/cgroup/${pair%%=*}")" "${pair#*=}"
      done
      ;;
    overlayfs)
      expect "$(docker exec security-lab-demo cat /etc/issue)" modified
      docker run --rm alpine:3.21 cat /etc/issue | grep -q 'Welcome to Alpine Linux'
      ;;
    kernel-security)
      expect "$(docker exec security-lab-secure id -u)" 10001
      expect "$(docker inspect security-lab-secure --format '{{.HostConfig.ReadonlyRootfs}}')" true
      docker exec security-lab-secure grep -Eq '^CapEff:[[:space:]]+0+$' /proc/1/status
      docker exec security-lab-secure grep -Eq '^CapBnd:[[:space:]]+0+$' /proc/1/status
      docker exec security-lab-secure grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/1/status
      docker exec security-lab-secure grep -Eq '^Seccomp:[[:space:]]+2$' /proc/1/status
      ;;
    networking)
      docker run --rm --network security-lab-net alpine:3.21 wget -T 10 -qO- http://security-lab-nginx | grep -q 'Welcome to nginx!'
      ;;
    k8s-self-heal)
      wait "$setup_pid"
      expect "$(k get nodes -o name | wc -l | tr -d ' ')" 3
      expect "$(k get deployment web -o jsonpath='{.status.readyReplicas}')" 3
      expect "$(k exec deploy/web -- id -u)" 0
      ;;
    k8s-hardening)
      active_pods=$(k get pods -l app=web -o go-template='{{range .items}}{{if not .metadata.deletionTimestamp}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}')
      expect "$(printf '%s\n' "$active_pods" | wc -l | tr -d ' ')" 3
      for pod in $active_pods; do
        expect "$(k exec "$pod" -- id -u)" 10001
        expect "$(k exec "$pod" -- cat /sys/fs/cgroup/memory.max)" 134217728
        k exec "$pod" -- grep -Eq '^CapEff:[[:space:]]+0+$' /proc/1/status
        k exec "$pod" -- grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/1/status
        k exec "$pod" -- grep -Eq '^Seccomp:[[:space:]]+2$' /proc/1/status
      done
      ;;
    cleanup)
      [ ! -e .lab/kubeconfig ] && [ ! -e .lab/cluster-id ] && [ ! -e .lab/setup-status ] || fail 'Cluster state remains after cleanup.'
      [ -x .lab/bin/kind ] && [ -x .lab/bin/kubectl ] || fail 'Cached tools were removed.'
      expect "$(docker ps -aq --filter label=io.k8s-lab.owner=security-lab)" ''
      expect "$(docker network ls -q --filter label=io.k8s-lab.owner=security-lab)" ''
      if .lab/bin/kind get clusters 2>/dev/null | grep -qx "${LAB_CLUSTER_NAME:-security-lab}"; then
        fail 'The lab cluster still exists.'
      fi
      while IFS= read -r container_id; do
        docker container inspect "$container_id" >/dev/null
      done < "$cells_dir/unrelated-containers"
      ;;
  esac
done < "$cells_dir/order"

printf '\nAll 10 notebook cells and lab state checks passed. Lab resources cleaned up.\n'
