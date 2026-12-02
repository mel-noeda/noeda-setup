#!/usr/bin/env bash
# Noeda developer workstation on macOS or Linux: an Ubuntu VM with Lima, and the noe toolchain in it.
#
# The macOS/Linux counterpart of 01-install-wsl.ps1 + 02-install-toolchain.sh, in one command.
# Everything for noe (Docker Engine, Git, gh, the SSH key, the checkout, Node, Dapr, pyenv, the
# backend virtualenv) lives in one Ubuntu VM. The host keeps only Lima (plus QEMU on Linux) and
# your editor, which connects to the VM with Remote-SSH. Stop the VM when you are done; delete it
# to remove nearly everything.
#
#   bash 01-install-lima.sh [--name noe] [--cpus N] [--memory GiB] [--disk GiB]
#                           [-- <options for 02-install-toolchain.sh, e.g. --mirror de>]
#
# Needs: macOS 13+ (Apple's Virtualization.framework) or Linux with KVM; curl; sudo.
# Safe to run again: installs only what is missing, then reruns the in-VM setup (which also checks
# before it installs). Day to day:
#   limactl start noe      # start the VM (a few seconds)
#   limactl stop noe       # stop it: frees its CPU and memory
#   limactl delete noe     # remove the VM and its disk (code, images, keys inside it)
#
# Why these VM settings (see docs/NOTES.md, "macOS and Linux hosts"):
#   - user.uid 1000: noe's container user 'vscode' is uid 1000. The checkout and the SSH agent
#     socket are bind-mounted into the container, so the VM user must have the same uid.
#     Lima's default is your host uid (usually 501 on macOS), which would make both unwritable.
#   - no mounts: the VM cannot see your files (Lima mounts your home read-only by default).
#     The setup script is copied in instead.
#   - ssh.forwardAgent false: Git keys live in the VM's own ssh-agent, not on the host.
#   - vz + rosetta on macOS (Apple silicon: runs amd64 binaries in the arm64 VM if an image needs
#     it); qemu with KVM on Linux.
#   - containerd none: Lima's own rootless containerd + nerdctl is not needed; Docker Engine is
#     installed by 02-install-toolchain.sh.
#   - template ubuntu-26.04, not 'ubuntu-lts': 'ubuntu-lts' moves to the next LTS by itself.
# Do not name the VM colima, orbstack or docker-desktop: noe's devcontainer scripts pick their
# Docker/SSH handling from the daemon's host name.

set -euo pipefail

NAME="noe"
CPUS=""
MEMORY="8"
DISK="100"
SETUP_ARGS=()
LIMA_MIN_MAJOR=2   # template:ubuntu-26.04 and the --set expression need Lima 2.x
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/02-install-toolchain.sh"

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
    case "$1" in
        --name)   NAME="$2"; shift ;;
        --cpus)   CPUS="$2"; shift ;;
        --memory) MEMORY="$2"; shift ;;
        --disk)   DISK="$2"; shift ;;
        --) shift; SETUP_ARGS=("$@"); break ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option '$1' (options for the Ubuntu script go after --)" >&2; exit 2 ;;
    esac
    shift
done
case "$NAME" in colima|colima-*|orbstack|docker-desktop) echo "ERROR: pick another VM name" >&2; exit 2 ;; esac

step() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[1;33m  WARNING: %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- preflight
step "Preflight"
[ "$(id -u)" -ne 0 ] || die "Run as your normal user, not root (the script uses sudo where needed)."
[ -f "$SETUP_SCRIPT" ] || die "02-install-toolchain.sh not found next to this script."
command -v curl >/dev/null 2>&1 || die "curl is needed."
OS="$(uname -s)"
ARCH="$(uname -m)"   # arm64 / aarch64 / x86_64
case "$OS" in
    Darwin)
        major="$(sw_vers -productVersion | cut -d. -f1)"
        [ "$major" -ge 13 ] || die "macOS 13 or newer is needed (Apple's Virtualization.framework)."
        NCPU="$(sysctl -n hw.ncpu)"
        info "macOS $(sw_vers -productVersion), $ARCH"
        ;;
    Linux)
        if grep -qi microsoft /proc/version 2>/dev/null; then
            die "This is WSL. On Windows, Ubuntu in WSL is the VM: run 02-install-toolchain.sh in it instead."
        fi
        NCPU="$(nproc)"
        . /etc/os-release
        info "${PRETTY_NAME:-Linux}, $ARCH"
        ;;
    *) die "Unsupported host: $OS. Use 01-install-wsl.ps1 on Windows." ;;
esac
if [ -z "$CPUS" ]; then
    CPUS=$(( NCPU / 2 )); [ "$CPUS" -ge 4 ] || CPUS=4
fi
info "VM '$NAME': $CPUS CPUs, ${MEMORY} GiB RAM, ${DISK} GiB disk (allocated as it fills)"

# ---------------------------------------------------------------- linux: kvm + qemu
if [ "$OS" = Linux ]; then
    step "KVM and QEMU"
    [ -e /dev/kvm ] || die "/dev/kvm not found. Enable virtualization (Intel VT-x / AMD-V) in the BIOS/UEFI, or nested virtualization if this machine is itself a VM."
    if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
        sudo usermod -aG kvm "$USER"
        die "Added $USER to group kvm so Lima can use /dev/kvm. Log out and back in, then run this script again."
    fi
    info "/dev/kvm: usable"
    case "$ARCH" in
        x86_64)  QEMU_BIN=qemu-system-x86_64 ;;
        aarch64) QEMU_BIN=qemu-system-aarch64 ;;
        *) die "Unsupported architecture: $ARCH" ;;
    esac
    if command -v "$QEMU_BIN" >/dev/null 2>&1 && command -v qemu-img >/dev/null 2>&1; then
        info "QEMU: present ($("$QEMU_BIN" --version | head -n 1))"
    else
        if command -v apt-get >/dev/null 2>&1; then
            if [ "$ARCH" = x86_64 ]; then pkgs=(qemu-system-x86 qemu-utils)
            else pkgs=(qemu-system-arm qemu-efi-aarch64 qemu-utils); fi
            sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
        elif command -v dnf >/dev/null 2>&1; then
            sudo dnf install -y qemu-kvm qemu-img
        elif command -v pacman >/dev/null 2>&1; then
            sudo pacman -S --needed --noconfirm qemu-base
        else
            die "Install QEMU ($QEMU_BIN and qemu-img) with your package manager, then run again."
        fi
        info "QEMU: installed"
    fi
fi

# ---------------------------------------------------------------- lima
step "Lima"
lima_major() { limactl --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n 1 | cut -d. -f1; }
sha256_check() {   # reads "hash  file" lines on stdin
    if command -v sha256sum >/dev/null 2>&1; then sha256sum -c --quiet -
    else shasum -a 256 -c -s -; fi
}
install_lima_release() {   # the official release archive, into /usr/local
    local tag ver file tmp
    tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/lima-vm/lima/releases/latest)"
    tag="${tag##*/}"; ver="${tag#v}"
    [ -n "$ver" ] || die "Could not find the latest Lima release on GitHub."
    file="lima-${ver}-${OS}-${ARCH}.tar.gz"   # e.g. lima-2.3.0-Darwin-arm64, lima-2.3.0-Linux-x86_64
    tmp="$(mktemp -d)"
    curl -fsSL -o "$tmp/$file" "https://github.com/lima-vm/lima/releases/download/${tag}/${file}"
    curl -fsSL -o "$tmp/SHA256SUMS" "https://github.com/lima-vm/lima/releases/download/${tag}/SHA256SUMS"
    (cd "$tmp" && grep "  ${file}\$" SHA256SUMS | sha256_check) || die "Lima checksum mismatch for $file"
    sudo mkdir -p /usr/local
    sudo tar -xzf "$tmp/$file" -C /usr/local
    rm -rf "$tmp"
    hash -r
}
had_lima="$(limactl --version 2>/dev/null | awk '{print $NF}' || true)"
if [ -n "$had_lima" ] && [ "$(lima_major)" -ge "$LIMA_MIN_MAJOR" ]; then
    info "present: limactl $had_lima"
else
    [ -z "$had_lima" ] || info "limactl $had_lima is older than $LIMA_MIN_MAJOR.0: updating"
    if command -v brew >/dev/null 2>&1; then
        if brew list lima >/dev/null 2>&1; then brew upgrade lima; else brew install lima; fi
    else
        install_lima_release
    fi
    info "installed: $(limactl --version)"
    [ "$(lima_major)" -ge "$LIMA_MIN_MAJOR" ] || die "limactl is still older than $LIMA_MIN_MAJOR.0 (check which limactl is first on PATH: $(command -v limactl))."
fi

# ---------------------------------------------------------------- vm
step "Ubuntu VM ($NAME)"
# Capture first (with pipefail, 'cmd | grep -q' can fail on SIGPIPE even when it matches).
EXISTING="$(limactl list --format '{{.Name}}' 2>/dev/null || true)"
case $'\n'"$EXISTING"$'\n' in
    *$'\n'"$NAME"$'\n'*) info "VM exists (its settings are kept; delete it with 'limactl delete $NAME' to change them)" ;;
    *)
        VM_ARGS=()
        if [ "$OS" = Darwin ]; then
            VM_ARGS=(--vm-type vz)
            [ "$ARCH" = arm64 ] && VM_ARGS+=(--rosetta)
        else
            VM_ARGS=(--vm-type qemu)
        fi
        limactl create --name "$NAME" --tty=false "${VM_ARGS[@]}" \
            --cpus "$CPUS" --memory "$MEMORY" --disk "$DISK" \
            --containerd none \
            --set '.mounts = [] | .user.uid = 1000 | .ssh.forwardAgent = false' \
            template:ubuntu-26.04
        info "VM created" ;;
esac
if [ "$(limactl list --format '{{.Status}}' "$NAME")" != "Running" ]; then
    limactl start "$NAME"
fi
VM_UID="$(limactl shell "$NAME" id -u | tr -d '\r')"
[ "$VM_UID" = "1000" ] || die "VM user has uid $VM_UID, not 1000: Git and file writes in the dev container would fail. Delete the VM (limactl delete $NAME) and check the Lima template."
info "running, VM user uid 1000"

# ---------------------------------------------------------------- toolchain
step "Install the toolchain inside the VM (02-install-toolchain.sh --headless)"
limactl copy "$SETUP_SCRIPT" "$NAME:/tmp/02-install-toolchain.sh"
limactl shell --workdir / "$NAME" env NOEDA_VM_NAME="$NAME" \
    bash /tmp/02-install-toolchain.sh --headless "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}"

# 02-install-toolchain.sh adds the VM user to group docker. A running VM only applies that after a
# restart (the user's systemd manager keeps its old groups), so restart once if it is pending.
VM_USER="$(limactl shell "$NAME" id -un | tr -d '\r')"
GROUPS_NOW="$(limactl shell "$NAME" id -nG | tr -d '\r')"
GROUPS_NEXT="$(limactl shell "$NAME" id -nG "$VM_USER" | tr -d '\r')"
case " $GROUPS_NOW " in
    *" docker "*) ;;
    *) case " $GROUPS_NEXT " in
           *" docker "*)
               step "Restart the VM ($VM_USER joined group docker)"
               limactl stop "$NAME"
               limactl start "$NAME" ;;
       esac ;;
esac

# ---------------------------------------------------------------- editor access
step "SSH access for the editor"
# Lima writes ~/.lima/<name>/ssh.config with a 'Host lima-<name>' entry. Include it so the
# editor's Remote-SSH can connect. It must come before any Host block, so it goes at the top.
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
touch "$HOME/.ssh/config"
INCLUDE_LINE="Include ~/.lima/*/ssh.config"
if ! grep -qxF "$INCLUDE_LINE" "$HOME/.ssh/config"; then
    cp "$HOME/.ssh/config" "$HOME/.ssh/config.bak-noeda"
    { printf '%s\n\n' "$INCLUDE_LINE"; cat "$HOME/.ssh/config.bak-noeda"; } > "$HOME/.ssh/config"
    chmod 600 "$HOME/.ssh/config"
    info "added '$INCLUDE_LINE' to ~/.ssh/config (backup: config.bak-noeda)"
else
    info "present: '$INCLUDE_LINE' in ~/.ssh/config"
fi
if ssh -o BatchMode=yes "lima-$NAME" true; then
    info "ssh lima-$NAME: OK"
else
    warn "'ssh lima-$NAME' failed. Check: limactl list; ~/.lima/$NAME/ssh.config; the Include line in ~/.ssh/config."
fi

step "Editor extensions (on the host)"
install_ext() {   # editor extension-id label
    if "$1" --list-extensions 2>/dev/null | grep -qix "$2"; then info "$1: $3 present"
    elif "$1" --install-extension "$2" >/dev/null 2>&1; then info "$1: $3 installed"
    else warn "$1: install $3 ($2) by hand"; fi
}
found_editor=0
if command -v cursor >/dev/null 2>&1; then
    found_editor=1
    install_ext cursor anysphere.remote-ssh Remote-SSH
    install_ext cursor anysphere.remote-containers "Dev Containers"
fi
if command -v code >/dev/null 2>&1; then
    found_editor=1
    install_ext code ms-vscode-remote.remote-ssh Remote-SSH
    install_ext code ms-vscode-remote.remote-containers "Dev Containers"
fi
if [ "$found_editor" -eq 0 ]; then
    info "No 'cursor' or 'code' command found. Install Cursor or VS Code (https://cursor.com/downloads),"
    info "add its command to PATH, then run this script again for the Remote-SSH extension."
fi

step "Done"
cat <<EOF
  In Cursor or VS Code: Remote-SSH: Connect to Host > lima-$NAME, then open the noe folder in the VM
  (the path is printed above) and choose Dev Containers: Reopen in Container, or run noe directly
  in the VM as described above.
  When you are done for the day:  limactl stop $NAME
EOF
