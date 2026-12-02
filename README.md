# Noeda developer workstation setup (macOS, Linux, Windows)

Sets up a computer to develop on [`Noeda-AI/noe`](https://github.com/Noeda-AI/noe). Everything for
noe goes into **one Ubuntu VM**, which is your noe host:

| Host | The VM | You run |
|---|---|---|
| macOS | [Lima](https://lima-vm.io) VM | `01-install-lima.sh`: one command, it does everything |
| Linux | Lima VM (QEMU + KVM) | `01-install-lima.sh`: one command, it does everything |
| Windows 11 | WSL2 Ubuntu | `01-install-wsl.ps1` in PowerShell, then `02-install-toolchain.sh` in Ubuntu |

The host keeps only the VM tool and your editor. Inside the VM you work on noe in either of two
ways, and can switch between them:

- **Directly in the VM.** Python, Node and the Dapr sidecars run in the VM itself. Postgres,
  OpenFGA, Redis and the Dapr placement and scheduler services run as Docker containers that keep
  their data across restarts. Keeping that data in step with the branch you run is up to you.
- **In a dev container.** The editor reopens a checkout inside noe's dev container. Each checkout
  and branch gets its own Docker Compose project with its own databases, apart from the direct
  run's and from other checkouts'.

The stack and the order of events are drawn in [docs/architecture.md](docs/architecture.md).

## The scripts

| Script | Runs on | Does |
|---|---|---|
| [`01-install-lima.sh`](01-install-lima.sh) | macOS or Linux, normal terminal | Installs Lima (and QEMU on Linux), creates the VM `noe`, runs `02-install-toolchain.sh --headless` in it, connects your editor |
| [`01-install-wsl.ps1`](01-install-wsl.ps1) | Windows, admin PowerShell | Installs WSL2 and Ubuntu |
| [`02-install-toolchain.sh`](02-install-toolchain.sh) | Inside the Ubuntu VM | Installs everything else, clones noe, builds the backend virtualenv |

Every script checks what is already there and installs only what is missing or at the wrong
version, so it is safe to run again: to repair a failed run, or to pick up new pins after noe
changes them. `02-install-toolchain.sh` ends with a table of every component, its version, and
whether it was installed, updated or already present.

### What goes into the VM

| Component | Version | From |
|---|---|---|
| Docker Engine, Compose, Buildx | current | Docker's apt repository |
| Git, GitHub CLI (`gh`) | current | Ubuntu, GitHub's apt repository |
| Google Cloud CLI (`gcloud`), PostgreSQL client (`psql`) | current | Google's apt repository, Ubuntu |
| Node.js, pnpm | pinned | noe's `dev/versions.env` |
| Dapr CLI, `daprd` | pinned | noe's `dev/versions.env` |
| OpenFGA CLI (`fga`), Terraform | pinned | noe's `dev/versions.env` |
| pyenv, Python | Python pinned (3.12, newest patch) | pyenv from GitHub, Python built by pyenv |
| `companion_backend/.venv` | noe's backend requirements | `requirements.txt`, `requirements_api.txt`, `requirements_dev.txt` |
| SSH key + agent, key registered on GitHub; noe cloned to `~/work/noe` | | |
| WSL only: VS Code, Cursor, Chrome (or Firefox) | current | vendor apt repositories |

The pinned versions are read from the noe checkout after it is cloned, so noe stays the single
source of truth: they match noe's dev container image. The noe repository's own
`.devcontainer/install_toolchain.sh` is not used, because its Linux installers are written for the
image build (root, a `vscode` user, `/opt/venv`).

## What you need

- **All hosts:** 16 GB RAM or more, about 30 GB free disk, a GitHub account in the `Noeda-AI`
  organisation, and an internet connection (the first run downloads about 2 GB, and the first dev
  container build adds a 6 GB image).
- **macOS:** macOS 13 or newer, Apple silicon or Intel. Homebrew is optional: without it, Lima is
  installed from its official release into `/usr/local` (asks for your password).
- **Linux:** a 64-bit Intel/AMD or ARM machine with virtualization turned on (`/dev/kvm` must
  exist), `sudo`, and `apt`, `dnf` or `pacman` to install QEMU.
- **Windows:** Windows 11 (tested on Pro, build 26300), local administrator rights, and CPU
  virtualization turned on in the BIOS/UEFI (Intel VT-x or AMD-V/SVM).
- Optional on macOS and Linux: Cursor or VS Code with its `cursor` / `code` command on `PATH`, so
  the script can add the Remote-SSH and Dev Containers extensions.

## Setup on macOS or Linux

1. On the GitHub page of this repository, choose **Code > Download ZIP** and extract it (the
   repository is private, so a plain `curl` download needs a GitHub sign-in first).
2. In a terminal, in the extracted folder:

   ```bash
   bash 01-install-lima.sh 2>&1 | tee ~/noeda-setup.log
   ```

It asks for your password (for `sudo` on the host), then, inside the VM, for your name and email
for Git commits, a passphrase for the new SSH key, and a GitHub sign-in (open the URL it shows,
enter the code, authorize). The first run takes 15 to 25 minutes, mostly building Python and
installing the backend requirements.

Options: `--name`, `--cpus`, `--memory` (GiB, default 8), `--disk` (GiB, default 100); options
after `--` go to `02-install-toolchain.sh`, for example `bash 01-install-lima.sh -- --mirror de`.

Day to day: `limactl start noe` starts the VM, `limactl stop noe` stops it and frees its memory,
`limactl delete noe` removes it with everything inside. Then go to
[Work on noe](#work-on-noe).

## Setup on Windows

### 1. Download

On the GitHub page of this repository, choose **Code > Download ZIP**, then extract it anywhere
(for example in Downloads).

### 2. Install WSL and Ubuntu (Windows)

Open **PowerShell as administrator** (Start menu, type *PowerShell*, right-click, *Run as
administrator*). Go to the extracted folder (type `cd `, then drag the folder into the window)
and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\01-install-wsl.ps1
```

On a fresh machine this takes two runs:

1. The first run installs WSL. It then tells you to **reboot**.
2. After the reboot, run the same command again. It installs Ubuntu and, when asked, you create a
   **Linux username and password**. They are local to WSL and unrelated to your Windows or
   GitHub account. You need the password for `sudo`.

When it says *Ubuntu is installed*, it prints the exact command for the next step.

### 3. Install the toolchain (Ubuntu)

Open **Ubuntu** (Windows Terminal, the down-arrow menu, *Ubuntu*; or press Win+R and run
`wsl ~`). Run the command printed by step 2. It looks like this:

```bash
bash '/mnt/c/Users/<you>/Downloads/noeda-setup/02-install-toolchain.sh' 2>&1 | tee ~/install-toolchain.log
```

It installs everything listed in [What goes into the VM](#what-goes-into-the-vm), plus VS Code,
Cursor and Chrome. It asks you for:

1. your Linux password (for `sudo`),
2. your name and email for Git commits,
3. a passphrase for the new SSH key (recommended),
4. a GitHub sign-in: open the URL it shows, enter the code, and authorize.

If it ends with *Restart WSL*, run `wsl --shutdown` in PowerShell, then open Ubuntu again.

The clone only works if your GitHub account has access to `Noeda-AI/noe`. If you don't have it
yet, ask an organisation admin, then run the script again.

### 4. Open noe

In Ubuntu, `cd ~/work/noe`, then `cursor .` (or `code .`). Start the editor from this Ubuntu
shell so it inherits your SSH agent; the window shows **WSL: Ubuntu** at the bottom left. Then go
to [Work on noe](#work-on-noe).

### Optional: use Cursor or VS Code installed on Windows

The setup runs the **Linux** editors (their windows appear on the Windows desktop through WSLg).
If you prefer a native Windows editor window, install Cursor or VS Code on Windows (the
normal installer, or `.\scripts\win-tools.ps1 --cursor --install` from an admin PowerShell) and
connect it to Ubuntu. The code, Docker and Git stay in Ubuntu either way. The Windows editor has
its own sign-in, settings and extensions, separate from the Linux one.

**A. Remote-SSH (recommended).** `02-install-toolchain.sh` runs an SSH server in Ubuntu on
`127.0.0.1:2222` (keys only, not reachable from the network) and adds a host called `noe-wsl` to
your Windows `%UserProfile%\.ssh\config`. The connection goes through `wsl.exe`, so it also
starts WSL when it is not running.

1. Once, in PowerShell (not as administrator): `ssh-keygen -t ed25519` (press Enter for the
   default file; a passphrase is optional).
2. Run `02-install-toolchain.sh` again in Ubuntu, so it authorizes that key.
3. In Windows Cursor/VS Code: `Ctrl+Shift+P` > **Remote-SSH: Connect to Host** > `noe-wsl`
   (install the Remote-SSH extension first if asked). Open `/home/<you>/work/noe`.

Test the connection in PowerShell with `ssh noe-wsl`. Git works in the container, because sshd
gives the editor's server your Ubuntu SSH agent (`SSH_AUTH_SOCK`). To skip the SSH server, run
the script with `--no-ssh-server`.

**B. The WSL extension.** No SSH needed: in PowerShell run
`cursor --remote wsl+Ubuntu /home/<you>/work/noe` (or, in the editor, **WSL: Connect to WSL**
then **File > Open Folder**). The bottom left shows **WSL: Ubuntu**. Check Git before relying on
it: in the editor's terminal `echo $SSH_AUTH_SOCK` should print `/run/user/1000/openssh_agent`,
and the container start log should say *SSH agent: mounted*. If not, use option A.

In both cases, `cursor` or `code` typed in an Ubuntu shell still starts the Linux editor.

## Work on noe

Connect your editor to the VM first: on macOS and Linux, **Remote-SSH: Connect to Host** >
`lima-noe`; on Windows, as in step 4. Open the noe folder in the VM (`~/work/noe`; with a
worktree layout, the worktree you want, such as `~/work/noe/main`). The noe repository's
`developer-documentation` is the source of truth for the commands below.

**In a dev container:** `Ctrl+Shift+P` (`Cmd+Shift+P`) > **Dev Containers: Reopen in Container**.
The first build takes about 7 minutes and a 6 GB image. Then, in a terminal inside the container:

```bash
cd companion_backend
cp env.examples/.env.example .env      # first time only
./run_backend.sh --frontend --bootstrap dev@example.com
```

**Directly in the VM**, in a terminal on the VM (not in a container):

```bash
cd ~/work/noe
docker compose -f dev/compose.yaml -f dev/compose.cloud.yaml --env-file dev/versions.env up -d
cd companion_backend
cp env.examples/.env.example .env      # first time only
./run_backend.sh --frontend --bootstrap dev@example.com
```

The first command starts Postgres, OpenFGA, Redis and Dapr, published on the VM's `127.0.0.1`.
They keep running until you stop them (`docker compose ... down`; `down -v` also deletes their
data). `run_backend.sh` uses `companion_backend/.venv`, which the toolchain script built.

Either way, open http://localhost:5173 and sign in as `dev@example.com`. On macOS and Linux, Lima
forwards the VM's ports to your host; on Windows, WSL's mirrored networking does.

**One at a time:** a dev container publishes the app's ports (5173, 8000, 8001, 9090) on the VM's
`127.0.0.1`, and so does a direct run. Only one of them, and only one dev container, can serve the
app at a time. The databases do not clash: each dev container has its own, on its own network.

**Keeping the virtualenv current:** when noe's requirements or pins change, run
`02-install-toolchain.sh` again (on macOS and Linux, `01-install-lima.sh` again). It updates only
what changed. The virtualenv is built for the checkout's default worktree; for another worktree,
create one there the same way (see the noe docs).

## Good to know

- **Your code is inside the VM.** On Windows, `~/work/noe` in Ubuntu is not `C:\work\noe`; browse
  it from Windows at `\\wsl.localhost\Ubuntu\home\<you>\work\noe`. On macOS and Linux, the Lima VM
  does not see your host's files at all. Keep all code in the VM: the dev container needs Linux
  paths, and it is much faster than a shared folder.
- **Git works inside the container** because your SSH agent in the VM is forwarded into it.
- **No Docker Desktop.** Docker Engine runs inside the VM. On Windows, Docker Desktop can take over
  the `docker` command in Ubuntu; if you need it for something else, turn off its "integrate with
  my default WSL distro" option. Details are in [docs/NOTES.md](docs/NOTES.md).
- **WSL keeps `/etc/hosts` as it is.** The script sets `generateHosts=false` in `/etc/wsl.conf`,
  so the `dapr-scheduler` entry that `run_backend.sh` needs survives a restart. Windows hosts-file
  entries are no longer copied into Ubuntu.
- **No IDEs or dev tools are installed on Windows.** All development work takes place in WSL, so
  paths and references are the same as on Mac or Linux. You can keep two identities: sign in to
  your IDEs and tools with your Noeda account inside WSL, and use separate tools on Windows for
  personal projects, or none at all.

### Options for `02-install-toolchain.sh`

```bash
bash 02-install-toolchain.sh [--quiet] [--mirror CC] [--no-ssh-server] [--browser chrome|firefox | --nobrowser | --headless]
```

| Option | Effect |
|---|---|
| `--quiet` | Hide apt output |
| `--mirror de` | Use the Ubuntu mirror for a country (`de`, `ch`, `uk`, `us`, ...). Use it if `apt-get update` hangs at *Waiting for headers*. |
| `--browser chrome` (default, WSL) | Google Chrome in Ubuntu, a separate browser for noe logins and cookies |
| `--browser firefox` | Firefox from Mozilla's apt repository instead |
| `--nobrowser` | No browser in Ubuntu; links open in your Windows browser |
| `--no-ssh-server` | (WSL) Don't install the SSH server for Windows editors. Does not remove one installed earlier. |
| `--headless` | Lima VM without a desktop: no WSL settings, editors or browser. `01-install-lima.sh` passes it. |

## Troubleshooting/Known Issues

| Symptom | Fix |
|---|---|
| `running scripts is disabled on this system` | Use the full command from step 2, with `-ExecutionPolicy Bypass`. It changes no system setting. |
| Start-menu search shows an *Ubuntu* Store app | Don't install it. Open Ubuntu from Windows Terminal, or run `wsl ~` (Win+R). |
| Downloads inside Ubuntu are very slow, or `apt` seems stuck | Run the script again with `--mirror <country code>`. On WSL, run `wsl --shutdown` first; `01-install-wsl.ps1` already enables mirrored networking in `%UserProfile%\.wslconfig`. |
| `apt` says *Release file is not valid yet*, or sign-ins fail (dual boot with Linux) | The Windows clock is wrong. In an admin PowerShell: `reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f`, then *Settings > Time & language > Date & time > Sync now*. |
| `docker: permission denied` in the VM | Your new `docker` group applies after a restart: `wsl --shutdown` (Windows) or `limactl stop noe && limactl start noe`. |
| `pyenv: command not found` right after the setup | Open a new shell; the `~/.bashrc` block sets pyenv up for new shells. |
| *Reopen in Container* fails with `[UriError]` | You opened a Windows folder. Open the Ubuntu checkout: `cd ~/work/noe && cursor .`. The bottom left must show **WSL: Ubuntu**. |
| The script stops with *Docker Desktop is still providing 'docker'* | Remove Docker Desktop: `.\scripts\win-tools.ps1 --docker --uninstall`, then `wsl --shutdown`, then run the script again. |
| Linux: *Added you to group kvm* | Log out and back in, then run `01-install-lima.sh` again. |
| Virtualization or WSL errors at install, or Linux: */dev/kvm not found* | Enable Intel VT-x or AMD-V (SVM) in the BIOS/UEFI. |

More detail on these is in [docs/NOTES.md](docs/NOTES.md).

## Managing/Cleaning up Windows tools

If a machine was set up the old way (Docker Desktop, Git for Windows and so on), or you want a
Windows tool back, use [`scripts/win-tools.ps1`](scripts/win-tools.ps1). It prints a table of
what is installed, then installs or removes the tools you pick. Run it from an admin PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\win-tools.ps1                      # table, then asks what to do
powershell -ExecutionPolicy Bypass -File .\scripts\win-tools.ps1 --gh --install
powershell -ExecutionPolicy Bypass -File .\scripts\win-tools.ps1 --docker --git --uninstall
powershell -ExecutionPolicy Bypass -File .\scripts\win-tools.ps1 --all --uninstall --dry-run
```

Tools: `--cursor --vscode --docker --git --gh --wsl` (or `--all`). Add `--dry-run` to see what
would happen without changing anything, `--list` for the table only, and `--help` for the rest.
Removing WSL deletes every distro and its files, so it asks you to type `yes` first.

## Documentation

- [docs/architecture.md](docs/architecture.md): the stack and the order of operations, as diagrams.
- [docs/NOTES.md](docs/NOTES.md): working notes, findings and history, including the earlier
  Docker Desktop approach and why it was dropped.
