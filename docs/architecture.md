# Architecture

How the Noeda workstation setup fits together. For the steps to follow, see the
[README](../README.md).

## Idea

The developer's machine gets **one Ubuntu VM**, which is the noe host. The code, Docker, the
toolchain and the containers all live in that VM; the host keeps only the VM tool and the editor.

| Host | VM | Started by | Editor |
|---|---|---|---|
| macOS | Lima (`vz`, Rosetta on Apple silicon) | `01-install-lima.sh`, which then runs `02-install-toolchain.sh --headless` in the VM | On macOS, Remote-SSH to `lima-noe` |
| Linux | Lima (QEMU + KVM) | `01-install-lima.sh`, as on macOS | On Linux, Remote-SSH to `lima-noe` |
| Windows 11 | WSL2 Ubuntu | `01-install-wsl.ps1` (admin PowerShell), then the developer runs `02-install-toolchain.sh` in Ubuntu | Linux editors in WSL through WSLg, or Windows editors over Remote-SSH to `noe-wsl` |

`02-install-toolchain.sh` is the same script on every host. It installs the system packages,
clones noe, then installs noe's toolchain at the versions pinned in the checkout's
`dev/versions.env`, so the VM matches noe's dev container image.

Inside the VM, noe runs in either of two ways:

- **Directly in the VM.** `companion_backend/run_backend.sh` runs the Python services, the Dapr
  sidecars and Vite in the VM, with `companion_backend/.venv`. Postgres, OpenFGA, Redis and the
  Dapr placement and scheduler run as one long-lived Compose project (`dev/compose.yaml` with
  `dev/compose.cloud.yaml`, project `noe-cloud`), published on the VM's `127.0.0.1`.
- **In a dev container.** The editor reopens a checkout in noe's dev container. Each checkout and
  branch gets its own Compose project: the workspace container plus its own Postgres, OpenFGA,
  Redis and Dapr on a private network.

Why it is built this way:

- **noe's dev container needs Linux paths.** Its `devcontainer.json` mounts the checkout at the
  same path as on the host. A checkout on `C:\` or on a shared Mac folder breaks that, so the
  checkout lives in the VM (`~/work/noe`).
- **No Docker Desktop.** Docker Engine runs in the VM as a systemd service. One engine, one image
  cache, no licence question.
- **SSH instead of HTTPS credentials.** The dev container forwards an SSH agent and nothing
  else, so Git inside the container only works with an SSH key. The key and agent live in the
  VM, and the script registers the public key on GitHub.
- **The VM user is uid 1000**, like the dev container's `vscode` user, so the bind-mounted
  checkout and agent socket are writable in the container. WSL's first user is uid 1000; the Lima
  VM is created with `user.uid = 1000`.

## The stack

```mermaid
flowchart TB
  GH["GitHub<br/>Noeda-AI/noe"]

  subgraph Host["Host: macOS, Linux or Windows 11"]
    Inst["01-install-lima.sh (macOS, Linux)<br/>01-install-wsl.ps1 (Windows)"]
    Ed["Editor<br/>Remote-SSH, or WSLg on Windows"]

    subgraph VM["Ubuntu VM: Lima or WSL2, systemd"]
      Src["~/work/noe checkout"]
      Tools["Toolchain: Node, pnpm, Dapr, fga,<br/>Terraform, gcloud, psql, pyenv + .venv"]
      Agent["ssh-agent<br/>systemd user service"]
      Dockerd["Docker Engine<br/>dockerd + containerd"]
      Run["run_backend.sh<br/>(direct run)"]

      subgraph Local["Compose project noe-cloud (direct run)"]
        LInfra["postgres, openfga, redis,<br/>dapr-placement, dapr-scheduler"]
      end
      subgraph Ctr["Compose project per checkout (dev container)"]
        WS["workspace<br/>the dev container"]
        Infra["postgres, openfga, redis,<br/>dapr-placement, dapr-scheduler"]
      end
    end
  end

  Inst -->|"creates, runs 02-install-toolchain.sh"| VM
  Ed -->|"SSH / WSL"| VM
  Ed -->|"Reopen in Container"| Dockerd
  Dockerd --> Local
  Dockerd --> Ctr
  Tools --> Run
  Run -->|"127.0.0.1"| LInfra
  Src -->|"bind mount, same path"| WS
  Agent -->|"socket forwarded"| WS
  Agent -->|"SSH"| GH
```

## Order of operations

### macOS and Linux

| # | Where | Who | What happens |
|---|---|---|---|
| 1 | Browser | Developer | Downloads the ZIP of this repo from GitHub and extracts it |
| 2 | Terminal | `01-install-lima.sh` | Linux only: checks `/dev/kvm`, installs QEMU if missing |
| 3 | Terminal | `01-install-lima.sh` | Installs Lima 2.x if missing or older (Homebrew if present, else the release archive into `/usr/local`) |
| 4 | Terminal | `01-install-lima.sh` | Creates the VM `noe` from `template:ubuntu-26.04` if it does not exist; starts it; checks the VM user is uid 1000 |
| 5 | VM | `02-install-toolchain.sh --headless` | Copied in and run (see below) |
| 6 | Terminal | `01-install-lima.sh` | Restarts the VM once if the user joined group `docker` |
| 7 | Terminal | `01-install-lima.sh` | Adds `Include ~/.lima/*/ssh.config` to `~/.ssh/config`; installs Remote-SSH and Dev Containers in Cursor/VS Code |
| 8 | Editor | Developer | Remote-SSH to `lima-noe`, opens the checkout, then a dev container or a direct run |

### Windows

| # | Where | Who | What happens |
|---|---|---|---|
| 1 | Browser | Developer | Downloads the ZIP of this repo from GitHub and extracts it |
| 2 | Windows, admin PowerShell | `01-install-wsl.ps1` | Writes `%UserProfile%\.wslconfig` (mirrored networking), then runs `wsl --install -d Ubuntu`. On a fresh PC this installs WSL only. |
| 3 | Windows | Developer | Reboots |
| 4 | Windows, admin PowerShell | `01-install-wsl.ps1` | Run again: installs Ubuntu and prints the command for step 6 |
| 5 | Ubuntu | Developer | First start: creates a Linux username and password |
| 6 | Ubuntu | `02-install-toolchain.sh` | Started from the extracted ZIP via `/mnt/c/...` (see below) |
| 7 | Windows | Developer | Runs `wsl --shutdown` and reopens Ubuntu, only if the script asks |
| 8 | Ubuntu | Developer | `cd ~/work/noe`, `cursor .`, then a dev container or a direct run |

### Inside `02-install-toolchain.sh`

| # | Step | What it does |
|---|---|---|
| 1 | Preflight | Checks Ubuntu with systemd, not root; WSL unless `--headless`; that Docker Desktop is not providing `docker` |
| 2 | WSL settings | WSL only: `systemd=true`, `appendWindowsPath=false`, `generateHosts=false` in `/etc/wsl.conf` |
| 3 | apt sources | Adds retries and timeouts; switches to a country mirror with `--mirror` |
| 4 | Base packages | Git, curl, build tools, `psql`, and the libraries pyenv needs to build Python |
| 5 | Vendor repos | Docker, GitHub CLI and Google Cloud CLI (plus VS Code and Cursor on WSL) apt repositories and packages |
| 6 | Browser | WSL only: Chrome (default) or Firefox, or none with `--nobrowser` |
| 7 | Docker Engine | Starts the service and adds the user to the `docker` group |
| 8 | Shell setup | Writes a managed block in `~/.bashrc` (`SSH_AUTH_SOCK`, pyenv; on WSL also `BROWSER` and the WSL prompt skip) |
| 9 | Git identity | Asks for name and email if not set |
| 10 | SSH | Creates an ed25519 key and starts the systemd `ssh-agent` |
| 10b | SSH server | sshd sets `SSH_AUTH_SOCK` for Remote-SSH sessions. WSL: `openssh-server` on `127.0.0.1:2222` and host `noe-wsl` in the Windows `~/.ssh/config` (skip with `--no-ssh-server`) |
| 11 | GitHub | `gh auth login` (browser, device code), uploads the SSH public key, checks `ssh git@github.com` |
| 12 | Editors | WSL only: Dev Containers extension in VS Code and Cursor |
| 13 | noe checkout | `git clone git@github.com:Noeda-AI/noe.git ~/work/noe` over SSH; finds `dev/versions.env` there or in the worktree on `main` |
| 14 | Node.js, pnpm | Official Node tarball (checksum checked) into `/usr/local`; pnpm through npm |
| 15 | Dapr | Dapr CLI release into `/usr/local/bin`; `dapr init --slim` for `daprd`, copied to `/usr/local/bin` |
| 16 | fga, Terraform | OpenFGA CLI release; Terraform release (checksum checked) into `/usr/local/bin` |
| 17 | pyenv, Python | pyenv cloned to `~/.pyenv` (updated on later runs); `pyenv install` of the pinned minor's newest patch |
| 18 | Backend venv | `companion_backend/.venv` with noe's requirements; reinstalled only when a requirements file changes |
| 19 | Host settings | `dapr-scheduler` → `127.0.0.1` in `/etc/hosts` (noe's own script), needed by a direct run |
| 20 | Summary | Prints each component, its version, and whether it was installed, updated or present |

## What each script owns

| | `01-install-lima.sh` | `01-install-wsl.ps1` | `02-install-toolchain.sh` |
|---|---|---|---|
| Runs on | macOS or Linux, normal user | Windows, admin PowerShell | Ubuntu VM, normal user (uses `sudo`) |
| Needs | curl, sudo; KVM on Linux | PowerShell | Ubuntu with systemd, internet |
| Changes | Lima (and QEMU), `~/.lima/noe`, the top of `~/.ssh/config`, editor extensions | WSL2, Ubuntu, `%UserProfile%\.wslconfig` | apt sources and packages, `/usr/local/bin`, `~/.pyenv`, `~/.dapr`, `~/.bashrc` block, `~/.ssh`, `/etc/hosts`, `~/work/noe` (incl. `companion_backend/.venv`); WSL: `/etc/wsl.conf` |
| Safe to rerun | Yes | Yes | Yes: every step checks first |

`scripts/win-tools.ps1` is separate. It is an optional utility for installing and removing
Windows-side tools and is not part of the setup path.
