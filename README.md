### Windows:

1. **Enable WSL 2:**
   - Open **PowerShell as Administrator**
   - Run:
     ```powershell
     wsl --install
     ```
   - **Restart your computer** before continuing.

2. **Install Docker Desktop:**
   - Download and run installer from https://www.docker.com/products/docker-desktop/
   - During setup, keep **"Use WSL 2 instead of Hyper-V"** checked.
   - Restart, then launch **Docker Desktop** (you do not need to create a Docker account)

3. **Install VS Code, Git, `kind`, and `kubectl`:**
   - Open a **PowerShell** window and run:
     ```powershell
     winget install Microsoft.VisualStudioCode
     winget install Git.Git
     winget install Kubernetes.kind
     winget install Kubernetes.kubectl
     ```
   - Close and reopen PowerShell after installation so Windows reloads `PATH`.

### macOS (Apple Silicon & Intel)

1. **Install Docker Desktop:**
   - Download the matching installer (**Apple Chip** or **Intel Chip**) from https://www.docker.com/products/docker-desktop/
   - Drag Docker to `Applications`, launch it, grant permissions, and skip account sign-in if you do not have one.
   - Open Docker Desktop **Settings -> Resources** and confirm **Memory limit** is at least **4 GB**
   - 
2. **Install VS Code:**
   - Download from https://code.visualstudio.com/ and drag it to `Applications`.

3. **Install Homebrew:**
   - Open **Terminal** (`Cmd + Space`, type `Terminal`) and run:
     ```bash
     /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
     ```
     
4. **Install Git, `kind`, and `kubectl`:**
   ```bash
   brew install git kind kubectl
   ```

---

## 2: Clone the Starter Repo & Pull Images

Run these commands in **PowerShell** (Windows) or **Terminal** (macOS):

```bash
git clone https://github.com/evanwolo/k8s-lab.git | git@github.com:evanwolo/k8s-lab.git
cd k8s-sec-lab

docker pull kindest/node:v1.31.0
docker pull nginx:1.27-alpine
docker pull busybox:1.36
```

---

## Step 4: Verify Everything Works

### Windows

```powershell
docker info --format "Docker Running: {{.ServerVersion}}"
kind version
kubectl version --client
docker images --format "{{.Repository}}:{{.Tag}}" | Select-String -Pattern "kindest/node|nginx|busybox"
```

### macOS

```bash
docker info --format "Docker Running: {{.ServerVersion}}"
kind version
kubectl version --client
docker images --format "{{.Repository}}:{{.Tag}}" | grep -E "kindest/node|nginx|busybox"
```

### Expected Output

Your version numbers may vary slightly

```text
Docker Running: 27.x.x
kind v0.24.0 go1.22.x ...
Client Version: v1.31.x
busybox:1.36
kindest/node:v1.31.0
nginx:1.27-alpine
```
---
