| **shell** | bash |
| :-------- | :--- |

# Container security runbook

| Field | Value |
| :--- | :--- |
| Format | Live presentation Runme notebook |
| Focus | Linux container fundamentals to Kubernetes as the natural extension |
| Execution order | Run Section `0.1` before the presentation; start Section `0.2` in the background; review the Overview; run Sections `1`–`6` in order |
| Required files | `lab.sh`, `kind-config.yaml`, `cni/`, `k8s/`, application build files |

Run the cells from this repository's directory. Container demo cells recreate their own lab-labeled containers so they can be rerun. Section `5.1` resets the lab's `web` Deployment to its baseline before demonstrating recovery.

## 0. Setup

**0.1: Install tools and pull images**

```bash {"name":"preflight"}
# Stop on errors, unset variables, or failed pipeline commands.
set -euo pipefail
# Select binaries that match the host operating system and architecture.
os=$(uname -s | tr '[:upper:]' '[:lower:]')
case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  arm64|aarch64) arch=arm64 ;;
  *) echo 'Unsupported architecture'; exit 1 ;;
esac
mkdir -p .lab/bin
# Download pinned tools and their published checksums into the lab directory.
curl -fL "https://kind.sigs.k8s.io/dl/v0.33.0/kind-$os-$arch" -o .lab/bin/kind
curl -fL "https://kind.sigs.k8s.io/dl/v0.33.0/kind-$os-$arch.sha256sum" -o .lab/bin/kind.sha256
curl -fL "https://dl.k8s.io/release/v1.36.4/bin/$os/$arch/kubectl" -o .lab/bin/kubectl
curl -fL "https://dl.k8s.io/release/v1.36.4/bin/$os/$arch/kubectl.sha256" -o .lab/bin/kubectl.sha256
# Verify each download before making it executable.
for tool in kind kubectl; do
  expected=$(awk '{print $1}' ".lab/bin/$tool.sha256")
  if command -v sha256sum >/dev/null; then
    actual=$(sha256sum ".lab/bin/$tool" | awk '{print $1}')
  else
    actual=$(shasum -a 256 ".lab/bin/$tool" | awk '{print $1}')
  fi
  test "$actual" = "$expected" || { echo "Checksum failed: $tool"; exit 1; }
  chmod +x ".lab/bin/$tool"
done
# Cache images so the live demos do not need to pull them.
docker pull alpine:3.21
docker pull nginx:alpine
echo "Pre-flight ready."
```

| Verification | Expected result |
| :--- | :--- |
| 0.1 | `kind` and `kubectl` pass SHA-256 verification and are executable; `alpine:3.21` and `nginx:alpine` are cached locally. |

| Command or expression | Operation | Purpose |
| :--- | :--- | :--- |
| `set -euo pipefail` | Stops on failed commands, unset variables, and failed pipeline stages | Prevents later commands from hiding an earlier failure |
| `uname -s` / `uname -m` | Detects host OS (`linux`/`darwin`) and CPU architecture (`amd64`/`arm64`) | Selects the matching release binaries for the local machine |
| `curl -fL ... -o .lab/bin/...` | Downloads pinned `kind v0.33.0`, `kubectl v1.36.4`, and `.sha256` files | Installs isolated lab binaries without modifying system `PATH` |
| `sha256sum` / `shasum -a 256` + `test` | Compares computed file digest against the downloaded `.sha256` digest | Verifies binary integrity before marking files executable |
| `docker pull alpine:3.21` & `nginx:alpine` | Downloads base images ahead of time | Prevents network delays during the live container demos |

**0.2: Start cluster setup**

```bash {"background":"true","name":"setup-cluster"}
set -euo pipefail
bash lab.sh setup
```

| Verification | Expected result |
| :--- | :--- |
| 0.2 | Runs asynchronously in the background; completes with three `Ready` kind nodes, Calico CNI, CoreDNS, and loaded images. |

| Command or step | Operation | Purpose |
| :--- | :--- | :--- |
| `bash lab.sh setup` (`background: true`) | Runs preflight checks, creates a 3-node kind cluster, installs Calico CNI, builds `security-lab:1.0`, and loads images | Builds the Kubernetes environment in the background while container fundamentals are demonstrated |

## Overview

A container is **not** a virtual machine or nested operating system; it is an ordinary Linux process running directly on the host Linux kernel, wrapped in kernel-enforced boundaries rather than a virtualized hardware subsystem. By automating four Linux kernel subsystems (**namespaces**, **cgroups**, **union filesystems**, and **security modules**), a container runtime tricks a single process into believing it owns an entire machine.

### Docker and OCI

The **Open Container Initiative (OCI)** standardizes container image formats and container execution so any compatible runtime can instantiate containers independently of Docker. High-level container engines (`Docker`, `Podman`) build on OCI/CRI runtimes (`containerd`, `CRI-O`, `runc`, `crun`), while tools like `Docker Compose` orchestrate multi-container definitions through the engine API.

Docker delegates kernel operations through a layered stack:

| Layer | Responsibility |
| :--- | :--- |
| `Docker CLI` | Translates user commands into REST API requests over `/var/run/docker.sock`. |
| `dockerd` | Manages images, networks, volumes, and API routing. |
| `containerd` | Manages the container lifecycle (pulling images, preparing OverlayFS mounts) and spawns a `containerd-shim` process for each container. |
| `runc` | Low-level OCI runtime that performs the Linux syscalls (`clone()`, `pivot_root()`, cgroup/seccomp setup) to start the container, then exits. |

## 1. Namespaces

__How namespaces work:__
Linux namespaces partition global kernel resources so processes can only see resources scoped to their own namespace. When a container starts, `runc` invokes the `clone()` syscall with namespace flags (such as `CLONE_NEWPID` and `CLONE_NEWNET`) to place the process into isolated namespace instances, each inspectable on the host under `/proc/<PID>/ns/`.

- __PID namespace (`CLONE_NEWPID`):__ Gives the container its own process tree starting at PID `1`, hiding host processes while the process still exists on the host kernel.
- __Network namespace (`CLONE_NEWNET`):__ Gives a container its own loopback interface, virtual Ethernet (`veth`) device, IP address, routing table, and `iptables` rules.
- **Mount / UTS / IPC namespaces:** Isolate filesystem mount tables, hostnames, and inter-process communication.

**1.1: Inspect namespaces**

```bash {"name":"namespaces"}
set -euo pipefail
# Replace any lab-owned container from an earlier run.
bash lab.sh reset-container security-lab-demo
docker run -d --name security-lab-demo --label io.k8s-lab.owner=security-lab alpine:3.21 sleep infinity
# Compare the shared kernel and container userspace, then inspect process IDs.
docker exec security-lab-demo uname -a
docker exec security-lab-demo cat /etc/os-release
docker exec security-lab-demo ps
docker top security-lab-demo
# Compare namespace identifiers after joining the first container's network.
docker exec security-lab-demo ls -l /proc/1/ns/net
docker run --rm --network container:security-lab-demo alpine:3.21 ls -l /proc/self/ns/net
```

| Verification | Expected result |
| :--- | :--- |
| 1.1 | `ps` shows `sleep infinity` as PID `1`; `docker top` shows its real host PID; both `ls -l` commands output the identical `net:[...]` inode. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `bash lab.sh reset-container ...` | Removes an existing container only if it carries the lab ownership label | Allows demo cells to be rerun without name conflicts |
| `docker run -d --name ... --label ... alpine:3.21 sleep infinity` | Starts a detached container labeled `io.k8s-lab.owner=security-lab` | Keeps PID `1` alive for inspection; label enables safe scoped cleanup |
| `docker exec ... uname -a` & `cat /etc/os-release` | Prints host Linux kernel version and Alpine Linux userspace info | Proves containers share the host kernel while isolating userspace files |
| `docker exec ... ps` vs `docker top` | Displays `sleep` as PID `1` inside vs. its actual host PID outside | Demonstrates PID namespace visibility isolation without creating a VM |
| `ls -l /proc/1/ns/net` & `--network container:...` | Reads the network namespace inode, then joins a second container to it | Matching `net:[...]` inodes show how containers in a Kubernetes Pod share one network stack |

## 2. Resources and storage

**How cgroups work:**
Namespaces isolate *visibility* of resources, not *access to hardware*. Control groups (`cgroups`) solve this by metering and capping resource usage at the kernel scheduler and memory-manager levels. Modern Linux systems expose cgroups v2 as a virtual filesystem under `/sys/fs/cgroup/`. When resource flags (like `--memory` or `--cpus`) are passed to a container, Docker (via `containerd`/`runc`) creates a cgroup directory for that container, writes the limits to kernel control files, and registers the container's PID in `cgroup.procs`:

| Subsystem | Control file | Kernel enforcement |
| :--- | :--- | :--- |
| **CPU** | `cpu.max` | Kernel CPU scheduler bandwidth control throttles the process once it exceeds its time quota per period. |
| **Memory** | `memory.max` | Kernel memory controller enforces the hard cap; breaching it triggers the OOM killer specifically against processes inside that cgroup. |
| **PIDs** | `pids.max` | Caps total processes and threads to prevent fork bombs from exhausting the host's process table. |
| **I/O** | `io.max` | Throttles read/write throughput (bytes/sec or IOPS) to specific block devices. |

**2.1: Set resource limits**

```bash {"name":"cgroups"}
set -euo pipefail
# Limit memory, swap, CPU time, and the number of processes.
docker update --memory 128m --memory-swap 128m --cpus 0.5 --pids-limit 64 security-lab-demo
# Read the resulting limits from the container's cgroup files.
docker exec security-lab-demo sh -c '
  echo "memory.max:      $(cat /sys/fs/cgroup/memory.max)"
  echo "cpu.max:         $(cat /sys/fs/cgroup/cpu.max)"
  echo "memory.swap.max: $(cat /sys/fs/cgroup/memory.swap.max)"
  echo "pids.max:        $(cat /sys/fs/cgroup/pids.max)"
'
```

| Verification | Expected result |
| :--- | :--- |
| 2.1 | `memory.max` is `134217728`; `cpu.max` is `50000 100000`; `memory.swap.max` is `0`; `pids.max` is `64`. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `docker update --memory 128m --memory-swap 128m` | Caps RAM at 128 MiB (`134217728` bytes) and disables swap | Enforces memory limits at the kernel memory-manager level |
| `--cpus 0.5` | Sets CPU quota to `50000` microseconds per `100000` microsecond period | Throttles CPU time via the kernel scheduler |
| `--pids-limit 64` | Caps total processes and threads at `64` | Contains fork bombs and runaway process creation |
| `cat /sys/fs/cgroup/...` | Reads cgroup v2 virtual filesystem control files inside the container | Verifies the kernel-enforced limits directly |

**How OverlayFS works:**
A container image is a stack of immutable filesystem layers (essentially tarballs of directory diffs). To turn those read-only layers into a writable root filesystem without duplicating data for every container, Docker uses **OverlayFS**, a kernel-level union filesystem that merges directories into one unified view:

- **`lowerdir` (read-only):** Immutable image layers shared on disk and in the kernel page cache across all containers running the same image.
- **`upperdir` (read-write):** A thin, per-container writable directory created specifically for one running container.
- __`merged`:__ The combined directory tree the container sees; once mounted, the runtime calls `pivot_root` to make `merged` the container's new `/`.

OverlayFS operates on **copy-on-write (CoW)**: reads pull directly from `lowerdir`; modifying an existing file copies it up into `upperdir` first and applies edits there; deleting a file writes a whiteout marker in `upperdir` that hides it in `merged`, leaving the underlying image untouched.

**2.2: Inspect filesystem changes**

```bash {"name":"overlayfs"}
set -euo pipefail
# Change a file in this container's writable layer and list the changes.
docker exec security-lab-demo sh -c 'echo modified > /etc/issue'
docker diff security-lab-demo
# A fresh container still sees the unchanged image file.
docker run --rm alpine:3.21 cat /etc/issue
```

| Verification | Expected result |
| :--- | :--- |
| 2.2 | `docker diff` reports `C /etc/issue`; the fresh `alpine:3.21` container prints the original Alpine banner. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `echo modified > /etc/issue` | Overwrites `/etc/issue` inside the running container | Triggers OverlayFS copy-on-write into the container's writable `upperdir` |
| `docker diff security-lab-demo` | Lists filesystem changes (`C` = Changed) in the container layer | Shows modifications isolated to this container instance |
| `docker run --rm alpine:3.21 cat /etc/issue` | Reads `/etc/issue` from a brand-new container | Confirms the shared base image `lowerdir` layers remain read-only and unmodified |

## 3. Security

**Security controls:**
Because every container shares the same host kernel, a kernel vulnerability or overly permissive container can lead to a host breakout. Container runtimes therefore layer three additional Linux kernel security mechanisms on top of namespaces and cgroups:

- __Linux Capabilities:__ Linux splits traditional `root` power into ~40 discrete privileges. Even when a container runs as UID `0`, Docker drops dangerous capabilities by default, such as `CAP_SYS_ADMIN` (mounting filesystems, loading kernel modules) and `CAP_SYS_TIME` (changing the system clock), and `--cap-drop ALL` strips the rest.
- __Seccomp-BPF:__ A kernel firewall for system calls. Docker applies a default profile that blocks roughly 44 of the 300+ Linux syscalls (such as `reboot`, `kexec_load`, and `swapon`), returning `EPERM` if a container attempts them.
- **LSMs (AppArmor / SELinux):** Mandatory Access Control frameworks that enforce fine-grained rules on which files, sockets, and `/proc` or `/sys` paths a container process can touch.
- **Non-root & `NoNewPrivs`:** Running as a non-root numeric UID (`10001`) alongside `no-new-privileges` prevents setuid binaries or file capabilities from elevating privileges, while a read-only rootfs blocks runtime tampering in `upperdir`.

**3.1: Test security controls**

```bash {"name":"kernel-security"}
set -euo pipefail
bash lab.sh reset-container security-lab-secure
# Run as a non-root user with no capabilities and a read-only root filesystem.
docker run -d --name security-lab-secure --label io.k8s-lab.owner=security-lab \
  --user 10001:10001 \
  --cap-drop ALL \
  --security-opt no-new-privileges=true \
  --read-only \
  alpine:3.21 sleep infinity

# Inspect the process identity and kernel security settings.
docker exec security-lab-secure id
docker exec security-lab-secure grep -E 'CapEff|CapBnd|Seccomp|NoNewPrivs' /proc/1/status
# Require the write to fail specifically because the filesystem is read-only.
if write_result=$(docker exec security-lab-secure touch /tmp/lab-test 2>&1); then
  echo 'ERROR: the root filesystem should be read-only' >&2
  exit 1
fi
printf '%s\n' "$write_result"
[[ "$write_result" == *'Read-only file system'* ]]
```

| Verification | Expected result |
| :--- | :--- |
| 3.1 | `uid=10001 gid=10001`; `CapEff` and `CapBnd` are all zeros; `NoNewPrivs: 1`; `Seccomp: 2`; `touch` fails with `Read-only file system`. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `--user 10001:10001` + `id` | Runs the process as non-root numeric UID/GID `10001` | Eliminates UID `0` (`root`) identity inside the container |
| `--cap-drop ALL` | Clears all Linux capabilities (`CapEff=0`, `CapBnd=0`) | Removes granular kernel privileges from the process and bounding set |
| `--security-opt no-new-privileges=true` | Sets `NoNewPrivs: 1` alongside Docker's default `Seccomp: 2` filter | Blocks privilege escalation via setuid binaries and filters dangerous syscalls |
| `--read-only` + `touch /tmp/lab-test` | Mounts rootfs read-only and checks that a write fails with `Read-only file system` | Confirms filesystem protection while rejecting unrelated command failures |

## 4. Networking

__How container networking works:__
Each container's `CLONE_NEWNET` namespace starts isolated with only a loopback interface. To let containers communicate, the container engine wires a virtual Ethernet (`veth`) pair from each container's network namespace into a host Linux bridge, assigns private IP addresses, programs routing/`iptables` rules, and, on user-defined bridges, provides embedded DNS resolution by container name.

**4.1: Test networking and DNS**

```bash {"name":"networking"}
set -euo pipefail
# Create the demo network and start a named HTTP server on it.
bash lab.sh demo-network
bash lab.sh reset-container security-lab-nginx
docker run -d --name security-lab-nginx --label io.k8s-lab.owner=security-lab --network security-lab-net nginx:alpine
# Resolve the server by container name and request its welcome page.
docker run --rm --network security-lab-net alpine:3.21 wget -T 10 -qO- http://security-lab-nginx | head -n 6
```

| Verification | Expected result |
| :--- | :--- |
| 4.1 | `wget` resolves `security-lab-nginx` over the bridge network and prints the first 6 lines of the Nginx welcome HTML. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `bash lab.sh demo-network` | Creates or reuses the lab-owned bridge network | Wires virtual Ethernet (`veth`) pairs and enables automatic container DNS |
| `docker run -d ... --network security-lab-net nginx:alpine` | Attaches an Nginx container to the custom bridge | Provides an HTTP target reachable by container name |
| `wget -T 10 -qO- http://security-lab-nginx \| head -n 6` | Queries Nginx by name from an ephemeral container | Verifies in-network DNS resolution and bridge routing |

## 5. Kubernetes

**How Kubernetes works:**
Kubernetes does not replace Linux containers or invent new kernel isolation; it schedules and reconciles them across nodes using the exact same OCI stack (`kubelet` → `containerd` → `runc`):

- A __Pod__ groups containers that share a network namespace (`CLONE_NEWNET`, just like `--network container:...` in Section 1.1) and storage context.
- A **Deployment** wraps Pods in a declarative reconciliation loop, automatically replacing failed or deleted containers to maintain the desired replica count.

**5.1: Deploy and test recovery**

```bash {"name":"k8s-self-heal"}
set -euo pipefail
# Wait for setup and restore the baseline deployment for repeatable runs.
bash lab.sh wait
bash lab.sh kubectl get nodes -o wide
bash lab.sh kubectl delete deployment web --ignore-not-found --wait=true
bash lab.sh kubectl apply -f k8s/deployment.yaml
bash lab.sh kubectl rollout status deployment/web --timeout=180s
bash lab.sh kubectl get pods -l app=web -o wide

# Delete one Pod and wait for the Deployment to replace it.
old_pod=$(bash lab.sh kubectl get pods -l app=web -o jsonpath='{.items[0].metadata.name}')
bash lab.sh kubectl delete pod "$old_pod" --wait=true
bash lab.sh kubectl wait --for=condition=Ready pod -l app=web --timeout=180s
bash lab.sh kubectl rollout status deployment/web --timeout=180s
bash lab.sh kubectl get pods -l app=web -o wide
```

| Verification | Expected result |
| :--- | :--- |
| 5.1 | Three nodes are `Ready`; three `web` Pods become `Ready`; the deleted Pod is automatically replaced with a new Pod name. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `bash lab.sh wait` | Waits for background setup to finish and reports setup failures | Ensures the cluster and application image are ready before deployment |
| `kubectl get nodes -o wide` | Lists the control-plane and worker nodes | Confirms the background `lab.sh setup` cluster is operational |
| `kubectl delete deployment web --ignore-not-found --wait=true` | Removes the previous lab Deployment, if present | Restores a root baseline when rerunning after the hardening demo |
| `kubectl apply -f k8s/deployment.yaml` + `rollout status` | Creates a 3-replica `web` Deployment and waits for readiness | Establishes a permissive baseline (`root`) across cluster nodes |
| `old_pod=$(kubectl get pods ... -o jsonpath=...)` | Captures the name of one running `web` Pod | Selects a target Pod for the self-healing test |
| `kubectl delete pod` + `wait --for=condition=Ready` + `rollout status` | Deletes the Pod and waits for the Deployment to recover | Demonstrates Deployment reconciliation replacing failed containers automatically |

**Kubernetes security settings:**
Every hardening flag from Sections 2 and 3 maps one-to-one into Kubernetes Pod YAML, and `containerd`/`runc` enforces the identical Linux kernel primitives on the worker node:

- `runAsNonRoot: true` + `runAsUser: 10001` → non-root UID `10001` (Section 3.1)
- `capabilities.drop: ["ALL"]` → `CapEff: 0000000000000000` (Section 3.1)
- `allowPrivilegeEscalation: false` + `seccompProfile.type: RuntimeDefault` → `NoNewPrivs: 1` and `Seccomp: 2` (Section 3.1)
- `readOnlyRootFilesystem: true` → immutable rootfs blocking OverlayFS `upperdir` writes (Sections 2.2 & 3.1)
- `resources.limits.memory: 128Mi` → cgroups v2 `/sys/fs/cgroup/memory.max` = `134217728` (Section 2.1)

**5.2: Apply and test security settings**

```bash {"name":"k8s-hardening"}
set -euo pipefail
# Inspect the baseline identity, then apply the hardened configuration.
bash lab.sh kubectl exec deploy/web -- id
bash lab.sh kubectl patch deployment web --type=strategic --patch-file k8s/deployment-hardened.yaml
bash lab.sh kubectl rollout status deployment/web --timeout=180s

# Check the new identity, security settings, and memory limit.
bash lab.sh kubectl exec deploy/web -- id
bash lab.sh kubectl exec deploy/web -- grep -E 'CapEff|NoNewPrivs|Seccomp' /proc/1/status
bash lab.sh kubectl exec deploy/web -- cat /sys/fs/cgroup/memory.max
# Confirm that writes fail specifically because the root filesystem is read-only.
if write_result=$(bash lab.sh kubectl exec deploy/web -- touch /tmp/lab-test 2>&1); then
  echo 'ERROR: the root filesystem should be read-only' >&2
  exit 1
fi
printf '%s\n' "$write_result"
[[ "$write_result" == *'Read-only file system'* ]]
```

| Verification | Expected result |
| :--- | :--- |
| 5.2 | Baseline `id` is `uid=0(root)`; post-patch `id` is `uid=10001`, `CapEff` is zero, `NoNewPrivs: 1`, `Seccomp: 2`, `memory.max` is `134217728`, and `touch` fails with `Read-only file system`. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `kubectl exec deploy/web -- id` (before patch) | Prints `uid=0(root)` inside the running baseline Pod | Shows the insecure default state prior to hardening |
| `kubectl patch deployment web --patch-file k8s/deployment-hardened.yaml` | Applies declarative `securityContext` and `resources.limits` | Translates the exact Docker flags from Sections 2 and 3 into Kubernetes YAML |
| `id` & `grep ... /proc/1/status` | Inspects UID, capabilities, `NoNewPrivs`, and `Seccomp` | Proves Kubernetes configures the exact same Linux kernel security flags via `containerd`/`runc` |
| `cat /sys/fs/cgroup/memory.max` | Reads the Pod container's cgroup v2 memory limit (`134217728`) | Proves Kubernetes `resources.limits` maps directly to cgroups |
| `touch /tmp/lab-test` | Checks that a write fails with `Read-only file system` | Confirms `readOnlyRootFilesystem: true` blocks runtime writes while rejecting unrelated command failures |

## 6. Cleanup

**6.1: Remove lab resources**

```bash {"name":"cleanup"}
set -euo pipefail
# Remove the cluster and lab-owned resources after the demo.
bash lab.sh cleanup
```

| Verification | Expected result |
| :--- | :--- |
| 6.1 | The kind cluster, labeled demo containers, custom bridge network, and cluster state are removed; cached tools in `.lab/bin/` and unrelated Docker resources are preserved. |

| Command or option | Operation | Purpose |
| :--- | :--- | :--- |
| `bash lab.sh cleanup` | Deletes the lab kind cluster and all resources labeled `io.k8s-lab.owner=security-lab` | Performs a safe, scoped teardown after the presentation |
