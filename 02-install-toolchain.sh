#!/usr/bin/env bash
# Noeda developer workstation - install the noe toolchain in an Ubuntu VM (WSL2 or Lima).
#
# Run INSIDE Ubuntu as your normal user (not root). sudo will ask for your Linux password.
#   bash 02-install-toolchain.sh              # WSL (Windows)
#   bash 02-install-toolchain.sh --headless   # Lima VM (macOS, Linux); 01-install-lima.sh runs this
#
# Safe to run again: every step checks what is already there and installs only what is missing
# or at the wrong version. A summary at the end lists each component and what was done.
# Interactive steps: sudo password, Git name/email, SSH key passphrase, GitHub sign-in.
#
# Installs / configures:
#   apt (official vendor repos): Docker Engine + Compose + Buildx, VS Code, Cursor, GitHub CLI (gh),
#                                Git, Google Cloud CLI, PostgreSQL client, and the libraries
#                                pyenv needs to build Python.
#   noe toolchain:               after cloning noe, at the versions pinned in its dev/versions.env:
#                                Node.js, pnpm, Dapr CLI + daprd, OpenFGA CLI, Terraform,
#                                pyenv + Python, and companion_backend/.venv with the backend
#                                requirements. The VM can then run noe outside a dev container
#                                (companion_backend/run_backend.sh) as well as in one.
#   SSH:                         ed25519 key, systemd ssh-agent, key registered on GitHub.
#                                The noe dev container forwards this agent, so Git works inside it.
#   WSL:                         /etc/wsl.conf (systemd on, Windows PATH not appended)
#   Browser:                     Google Chrome in Ubuntu by default (Google's apt repo, not a snap), as a
#                                separate browser for noe development and the default for links.
#                                --browser firefox installs Firefox instead (Mozilla's apt repo).
#                                --nobrowser installs none: links go to the Windows default browser.
#   SSH server:                  openssh-server on 127.0.0.1:2222, keys only, so Cursor/VS Code
#                                installed on WINDOWS can connect with Remote-SSH (host 'noe-wsl'
#                                in the Windows ~/.ssh/config, written by this script).
#                                --no-ssh-server skips it.
#
# --headless: for an Ubuntu VM with no desktop (Lima on macOS or Linux).
#   Skips the WSL checks and settings, the editors and the browser. The editor runs on the host
#   and connects to the VM with Remote-SSH. Docker, Git, gh, SSH, the noe checkout and the
#   toolchain are set up as usual. See 01-install-lima.sh and docs/NOTES.md.

set -euo pipefail

NOE_DIR="${NOE_DIR:-$HOME/work/noe}"
VM_NAME="${NOEDA_VM_NAME:-noe}"   # the Lima VM's name, passed in by 01-install-lima.sh
NOE_REPO_SSH="git@github.com:Noeda-AI/noe.git"
BLOCK_BEGIN="# >>> noeda-setup >>>"
BLOCK_END="# <<< noeda-setup <<<"

QUIET=0
MIRROR=""
HEADLESS=0
SSH_SERVER=1
SSH_PORT=2222
BROWSER_CHOICE=""
BROWSER_PREF_FILE="$HOME/.config/noeda-setup/browser"
USAGE="Usage: bash $(basename "$0") [--quiet] [--mirror CC] [--no-ssh-server]
                [--browser chrome|firefox | --nobrowser | --headless]
  --quiet          hide apt output
  --mirror CC      use the Ubuntu country mirror CC.archive.ubuntu.com (e.g. de, ch, uk, us)
                   instead of archive.ubuntu.com - use it when 'apt-get update' hangs at
                   'Waiting for headers'
  --headless       Ubuntu VM without a desktop (Lima on macOS or Linux): no WSL settings, no
                   editors, no browser. Connect your editor with Remote-SSH instead.
  --no-ssh-server  (WSL) do not install the SSH server. By default the script runs openssh-server
                   on 127.0.0.1:${SSH_PORT} (keys only) and adds a 'noe-wsl' host to your Windows
                   ~/.ssh/config, so Cursor/VS Code installed on Windows can use Remote-SSH.
                   Skipping it later does not remove a server installed earlier.

Browser - by default the script installs Google Chrome inside Ubuntu as a separate browser for
noe development (dev logins and cookies stay apart from your everyday Windows browser), and
makes it the default for links opened by Linux apps (Cursor/VS Code sign-in, gh, docs):
  --browser chrome   (default) Google Chrome, from Google's apt repo
                     (on non-amd64 machines, where Chrome is not available, Firefox is used)
  --browser firefox  Firefox, from Mozilla's apt repo (a .deb, not the snap)
  --nobrowser        install no browser in Ubuntu; links open in the Windows default browser
The choice is remembered for later runs. Switching to --nobrowser does not uninstall a browser
installed earlier - remove it with: sudo apt remove google-chrome-stable  (or: firefox)"
while [ $# -gt 0 ]; do
    case "$1" in
        --quiet) QUIET=1 ;;
        --mirror)
            [ $# -ge 2 ] || { echo "ERROR: --mirror needs a country code, e.g. --mirror de" >&2; exit 2; }
            MIRROR="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; shift
            [[ "$MIRROR" =~ ^[a-z]{2}$ ]] || { echo "ERROR: --mirror expects a 2-letter country code, got '$MIRROR'" >&2; exit 2; } ;;
        --browser)
            [ $# -ge 2 ] || { echo "ERROR: --browser needs one of: chrome, firefox (or use --nobrowser)" >&2; exit 2; }
            [ -z "$BROWSER_CHOICE" ] || { echo "ERROR: give only one of --browser / --nobrowser" >&2; exit 2; }
            BROWSER_CHOICE="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; shift
            case "$BROWSER_CHOICE" in
                chrome|firefox) ;;
                *) echo "ERROR: --browser expects chrome or firefox, got '$BROWSER_CHOICE' (or use --nobrowser)" >&2; exit 2 ;;
            esac ;;
        --nobrowser)
            [ -z "$BROWSER_CHOICE" ] || { echo "ERROR: give only one of --browser / --nobrowser" >&2; exit 2; }
            BROWSER_CHOICE="nobrowser" ;;
        --headless) HEADLESS=1 ;;
        --no-ssh-server) SSH_SERVER=0 ;;
        -h|--help) echo "$USAGE"; exit 0 ;;
        *) echo "ERROR: unknown option '$1'." >&2; echo "$USAGE" >&2; exit 2 ;;
    esac
    shift
done

if [ "$HEADLESS" -eq 1 ]; then
    [ -z "$BROWSER_CHOICE" ] || { echo "ERROR: --headless installs no browser; drop --browser / --nobrowser" >&2; exit 2; }
    BROWSER_CHOICE="headless"
# No --browser / --nobrowser given: keep the choice from an earlier run, else default to Chrome
# (Firefox on machines where Google ships no Chrome build, i.e. not amd64).
elif [ -z "$BROWSER_CHOICE" ]; then
    BROWSER_CHOICE="$(cat "$BROWSER_PREF_FILE" 2>/dev/null || true)"
    case "$BROWSER_CHOICE" in
        chrome|firefox|nobrowser) ;;
        windows) BROWSER_CHOICE="nobrowser" ;;   # value written by an earlier version of this script
        *) if [ "$(dpkg --print-architecture)" = "amd64" ]; then BROWSER_CHOICE="chrome"
           else BROWSER_CHOICE="firefox"; fi ;;
    esac
fi

SCRIPT_START=$(date +%s)
step() { printf '\n\033[1;36m=== [%s +%ss] %s ===\033[0m\n' "$(date +%H:%M:%S)" "$(( $(date +%s) - SCRIPT_START ))" "$*"; }

# apt wrappers: full output by default, so you can see what is downloaded and installed.
apt_update() {
    if [ "$QUIET" -eq 1 ]; then sudo apt-get update -qq
    else sudo apt-get update; fi
}
apt_install() {
    printf '  Installing: %s\n' "$*"
    if [ "$QUIET" -eq 1 ]; then
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" >/dev/null
    else
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
    fi
}
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[1;33m  WARNING: %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

# One line per component for the summary printed at the end.
SUMMARY=()
record() { SUMMARY+=("$(printf '%-20s %-16s %s' "$1" "$2" "$3")"); }   # component version action

NEEDS_RESTART=0

# The Linux 'cursor' (and 'code') launchers detect WSL and stop at a hidden
# "Do you want to continue anyway? [y/N]" prompt, recommending the Windows app instead.
# This setup deliberately runs the Linux editors through WSLg, so skip that prompt.
export DONT_PROMPT_WSL_INSTALL=1

# ---------------------------------------------------------------- preflight
step "Preflight"
[ "$(id -u)" -ne 0 ] || die "Run as your normal user, not root (the script uses sudo where needed)."
IS_WSL=0
grep -qi microsoft /proc/version && IS_WSL=1
if [ "$IS_WSL" -eq 0 ] && [ "$HEADLESS" -eq 0 ]; then
    die "This is not WSL. In a Lima VM (macOS, Linux), run with --headless; 01-install-lima.sh does this for you."
fi
ENV_LABEL="WSL"; [ "$IS_WSL" -eq 1 ] || ENV_LABEL="VM"
. /etc/os-release
[ "${ID:-}" = "ubuntu" ] || die "Expected Ubuntu, found ${ID:-unknown}."
info "Ubuntu ${VERSION_ID} (${VERSION_CODENAME}), $([ "$IS_WSL" -eq 1 ] && echo WSL || echo 'not WSL')$([ "$HEADLESS" -eq 1 ] && echo ', headless')"
if [ ! -d /run/systemd/system ]; then
    if [ "$IS_WSL" -eq 1 ]; then
        die "systemd is not running. Put 'systemd=true' under [boot] in /etc/wsl.conf, run 'wsl --shutdown' in Windows, then retry."
    fi
    die "systemd is not running. Docker Engine and the SSH agent need it; use a VM image that boots with systemd."
fi

if command -v docker >/dev/null 2>&1 && [ "$(docker info --format '{{.Name}}' 2>/dev/null || true)" = "docker-desktop" ]; then
    die "Docker Desktop is still providing 'docker' here. Uninstall Docker Desktop on Windows first (.\scripts\win-tools.ps1 --docker --uninstall), then run 'wsl --shutdown' and retry."
fi

sudo -v || die "sudo is required."
ARCH="$(dpkg --print-architecture)"

# ---------------------------------------------------------------- wsl.conf
ensure_wsl_conf() {   # section key value
    local section="$1" key="$2" value="$3"
    sudo touch /etc/wsl.conf
    if sudo grep -qE "^[[:space:]]*${key}[[:space:]]*=[[:space:]]*${value}[[:space:]]*$" /etc/wsl.conf; then
        return 0
    fi
    if sudo grep -qE "^[[:space:]]*${key}[[:space:]]*=" /etc/wsl.conf; then
        sudo sed -i -E "s|^[[:space:]]*${key}[[:space:]]*=.*|${key}=${value}|" /etc/wsl.conf
    elif sudo grep -qE "^\[${section}\]" /etc/wsl.conf; then
        sudo sed -i -E "/^\[${section}\]/a ${key}=${value}" /etc/wsl.conf
    else
        printf '\n[%s]\n%s=%s\n' "$section" "$key" "$value" | sudo tee -a /etc/wsl.conf >/dev/null
    fi
    NEEDS_RESTART=1
    info "set [${section}] ${key}=${value}"
}
if [ "$IS_WSL" -eq 1 ]; then
    step "WSL settings (/etc/wsl.conf)"
    ensure_wsl_conf boot systemd true
    # Keep Windows programs (git.exe, code.exe, ...) out of the Linux PATH.
    ensure_wsl_conf interop appendWindowsPath false
    # Keep /etc/hosts across restarts: noe's run_backend.sh needs 'dapr-scheduler' -> 127.0.0.1
    # there (added further down). WSL otherwise rewrites the file from Windows at every start.
    ensure_wsl_conf network generateHosts false
fi

# ---------------------------------------------------------------- apt sources
step "apt sources"
# Fail and retry slow mirrors instead of waiting forever at "Waiting for headers".
printf 'Acquire::Retries "3";\nAcquire::http::Timeout "30";\nAcquire::https::Timeout "30";\n' \
    | sudo tee /etc/apt/apt.conf.d/80noeda-network >/dev/null
UBUNTU_SOURCES=/etc/apt/sources.list.d/ubuntu.sources
if [ -n "$MIRROR" ]; then
    if [ -f "$UBUNTU_SOURCES" ]; then
        [ -f "$UBUNTU_SOURCES.orig" ] || sudo cp "$UBUNTU_SOURCES" "$UBUNTU_SOURCES.orig"
        sudo sed -i -E "s#https?://([a-z]{2}\.)?(archive|security)\.ubuntu\.com/ubuntu/?#http://${MIRROR}.archive.ubuntu.com/ubuntu/#g" "$UBUNTU_SOURCES"
        info "Ubuntu packages from http://${MIRROR}.archive.ubuntu.com/ubuntu/ (original saved as ubuntu.sources.orig)"
    else
        warn "$UBUNTU_SOURCES not found; --mirror ignored"
    fi
fi
grep -h '^URIs:' "$UBUNTU_SOURCES" 2>/dev/null | sort -u | sed 's/^/  /' || true

# ---------------------------------------------------------------- apt base
step "Base packages (apt)"
info "Refreshing package lists (first run on a new Ubuntu downloads ~200 MB)..."
apt_update
apt_install \
    ca-certificates curl gnupg git openssh-client procps file build-essential \
    libssl-dev zlib1g-dev libbz2-dev libreadline-dev libsqlite3-dev libncursesw5-dev \
    xz-utils tk-dev libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev \
    xdg-utils unzip jq lsof postgresql-client
info "git $(git --version | awk '{print $3}')"
record git "$(git --version | awk '{print $3}')" apt
record psql "$(psql --version | awk '{print $3}')" "apt (Ubuntu's own client)"

# ---------------------------------------------------------------- vendor apt repos
if [ "$HEADLESS" -eq 1 ]; then step "Vendor apt repositories (Docker, GitHub CLI, Google Cloud CLI)"
else step "Vendor apt repositories (Docker, VS Code, Cursor, GitHub CLI, Google Cloud CLI)"; fi
sudo install -d -m 0755 /etc/apt/keyrings /usr/share/keyrings

add_key() {   # url dest
    if [ ! -s "$2" ]; then
        curl -fsSL "$1" | sudo tee "$2" >/dev/null
        sudo chmod a+r "$2"
        info "key: $2"
    fi
}
write_source() {   # file content
    if [ ! -f "$1" ] || ! printf '%s\n' "$2" | sudo cmp -s - "$1"; then
        printf '%s\n' "$2" | sudo tee "$1" >/dev/null
        info "source: $1"
    fi
}

# Docker (https://docs.docker.com/engine/install/ubuntu/)
add_key https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.asc
write_source /etc/apt/sources.list.d/docker.sources "Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: ${ARCH}
Signed-By: /etc/apt/keyrings/docker.asc"

if [ "$HEADLESS" -eq 0 ]; then
# VS Code (https://code.visualstudio.com/docs/setup/linux). Same file and key names as
# Microsoft's instructions, so the package's own repo setup does not add a duplicate.
if [ ! -s /usr/share/keyrings/microsoft.gpg ]; then
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor | sudo tee /usr/share/keyrings/microsoft.gpg >/dev/null
    sudo chmod a+r /usr/share/keyrings/microsoft.gpg
    info "key: /usr/share/keyrings/microsoft.gpg"
fi
echo "code code/add-microsoft-repo boolean true" | sudo debconf-set-selections
write_source /etc/apt/sources.list.d/vscode.sources "Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: amd64,arm64,armhf
Signed-By: /usr/share/keyrings/microsoft.gpg"

# Cursor
add_key https://downloads.cursor.com/keys/anysphere.asc /etc/apt/keyrings/cursor.asc
write_source /etc/apt/sources.list.d/cursor.sources "Types: deb
URIs: https://downloads.cursor.com/aptrepo
Suites: stable
Components: main
Architectures: ${ARCH}
Signed-By: /etc/apt/keyrings/cursor.asc"
fi   # not headless

# GitHub CLI (https://github.com/cli/cli/blob/trunk/docs/install_linux.md#debian)
add_key https://cli.github.com/packages/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg
write_source /etc/apt/sources.list.d/github-cli.list "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main"

# Google Cloud CLI (https://cloud.google.com/sdk/docs/install#deb). Google's own file and key
# names, as noe's install_toolchain.sh uses: apt rejects one repository with two Signed-By keys.
if [ ! -s /usr/share/keyrings/cloud.google.gpg ]; then
    curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg | gpg --dearmor | sudo tee /usr/share/keyrings/cloud.google.gpg >/dev/null
    sudo chmod a+r /usr/share/keyrings/cloud.google.gpg
    info "key: /usr/share/keyrings/cloud.google.gpg"
fi
write_source /etc/apt/sources.list.d/google-cloud-sdk.list "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main"

apt_update
apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
if [ "$HEADLESS" -eq 1 ]; then apt_install gh google-cloud-cli
else apt_install code cursor gh google-cloud-cli; fi
info "gh $(gh --version | head -1 | awk '{print $3}')"
record docker "$(docker --version | awk '{print $3}' | tr -d ,)" apt
record gh "$(gh --version | head -1 | awk '{print $3}')" apt
record gcloud "$(gcloud --version 2>/dev/null | awk '/^Google Cloud SDK/{print $4}')" apt

# ---------------------------------------------------------------- browser (optional)
[ "$HEADLESS" -eq 1 ] || step "Browser for development ($BROWSER_CHOICE)"
case "$BROWSER_CHOICE" in
    headless) ;;   # no desktop in the VM: links are opened on the host
    firefox)
        # Mozilla's own .deb (https://support.mozilla.org/kb/install-firefox-linux). Ubuntu's
        # 'firefox' package is only a wrapper that installs the snap, so pin Mozilla's repo higher.
        add_key https://packages.mozilla.org/apt/repo-signing-key.gpg /etc/apt/keyrings/packages.mozilla.org.asc
        write_source /etc/apt/sources.list.d/mozilla.sources "Types: deb
URIs: https://packages.mozilla.org/apt
Suites: mozilla
Components: main
Signed-By: /etc/apt/keyrings/packages.mozilla.org.asc"
        printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' \
            | sudo tee /etc/apt/preferences.d/mozilla >/dev/null
        apt_update
        apt_install firefox
        info "$(firefox --version 2>/dev/null || echo 'firefox installed')"
        ;;
    chrome)
        [ "$ARCH" = "amd64" ] || die "Google Chrome for Linux is only available for amd64 (this is $ARCH). Use --browser firefox."
        # Chrome's package adds its own apt source on install; we manage the source here instead,
        # so tell it not to (otherwise apt warns about two sources with different keys).
        printf 'repo_add_once="false"\nrepo_reenable_on_distupgrade="false"\n' | sudo tee /etc/default/google-chrome >/dev/null
        add_key https://dl.google.com/linux/linux_signing_key.pub /etc/apt/keyrings/google-chrome.asc
        write_source /etc/apt/sources.list.d/google-chrome.sources "Types: deb
URIs: https://dl.google.com/linux/chrome/deb/
Suites: stable
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/google-chrome.asc"
        apt_update
        apt_install google-chrome-stable
        info "$(google-chrome-stable --version 2>/dev/null || echo 'google-chrome-stable installed')"
        ;;
    nobrowser)
        info "--nobrowser: no Linux browser installed; links open in the Windows default browser."
        for pkg in google-chrome-stable firefox; do
            if dpkg -s "$pkg" >/dev/null 2>&1; then
                info "note: $pkg is still installed from an earlier run (remove with: sudo apt remove $pkg)"
            fi
        done
        ;;
esac
if [ "$HEADLESS" -eq 1 ]; then
    info "docker $(docker --version | awk '{print $3}' | tr -d ,)"
else
    info "docker $(docker --version | awk '{print $3}' | tr -d ,), code $(code --version 2>/dev/null | head -1), cursor $(cursor --version 2>/dev/null | head -1)"
fi

# ---------------------------------------------------------------- docker engine
step "Docker Engine"
sudo systemctl enable --now docker.service containerd.service >/dev/null 2>&1
if ! [[ " $(id -nG "$USER") " == *" docker "* ]]; then
    sudo usermod -aG docker "$USER"
    NEEDS_RESTART=1
    info "added $USER to group docker (takes effect after a restart: 'wsl --shutdown', or stop and start the VM)"
fi
# Leftover from Docker Desktop's WSL integration: a credential helper that only exists on Windows.
if [ -f "$HOME/.docker/config.json" ] && grep -q 'desktop\.exe' "$HOME/.docker/config.json"; then
    mv "$HOME/.docker/config.json" "$HOME/.docker/config.json.docker-desktop.bak"
    info "moved Docker Desktop's ~/.docker/config.json aside (credsStore desktop.exe)"
fi
sudo docker run --rm hello-world >/dev/null && info "hello-world container ran"

# ---------------------------------------------------------------- shell setup
step "Shell setup (~/.bashrc)"
# Browser that Linux apps use for links (sign-ins, docs), from --browser.
case "$BROWSER_CHOICE" in
    firefox) BROWSER_DESKTOP="firefox.desktop";         BROWSER_CMD="firefox" ;;
    chrome)  BROWSER_DESKTOP="google-chrome.desktop";   BROWSER_CMD="google-chrome-stable" ;;
    *)       BROWSER_DESKTOP="windows-browser.desktop"; BROWSER_CMD="$HOME/.local/bin/windows-browser" ;;
esac
SSH_SOCK_LINE='export SSH_AUTH_SOCK="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/openssh_agent"'
BLOCK_SSH="# systemd user ssh-agent (ssh-agent.socket). The noe dev container forwards this socket.
$SSH_SOCK_LINE
# Load the GitHub key once per $ENV_LABEL session (asks for its passphrase).
if [[ \$- == *i* ]] && [ -S \"\$SSH_AUTH_SOCK\" ] && [ -f \"\$HOME/.ssh/id_ed25519\" ]; then
    ssh-add -l >/dev/null 2>&1 || ssh-add \"\$HOME/.ssh/id_ed25519\"
fi"
BLOCK_PYENV='# pyenv: the Python that companion_backend/.venv is built from.
export PYENV_ROOT="$HOME/.pyenv"
[ -d "$PYENV_ROOT/bin" ] && export PATH="$PYENV_ROOT/bin:$PATH"
command -v pyenv >/dev/null 2>&1 && eval "$(pyenv init - bash)"'
if [ "$HEADLESS" -eq 1 ]; then
    BLOCK="$BLOCK_BEGIN
# Managed by noeda-setup/02-install-toolchain.sh --headless - edits inside this block are overwritten.
$BLOCK_SSH
$BLOCK_PYENV
$BLOCK_END"
else
    BLOCK="$BLOCK_BEGIN
# Managed by noeda-setup/02-install-toolchain.sh - edits inside this block are overwritten.
# Linux VS Code/Cursor via WSLg on purpose: skip their 'install the Windows app instead' prompt.
export DONT_PROMPT_WSL_INSTALL=1
$BLOCK_SSH
$BLOCK_PYENV
# Browser for links from gh, Cursor/VS Code sign-in, etc. (choose with --browser).
export BROWSER=\"$BROWSER_CMD\"
$BLOCK_END"
fi
touch "$HOME/.bashrc"
tmp="$(mktemp)"
awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '$0==b{skip=1} !skip{print} $0==e{skip=0}' "$HOME/.bashrc" > "$tmp"
printf '%s\n' "$BLOCK" >> "$tmp"
mv "$tmp" "$HOME/.bashrc"
info "managed block written"

if [ "$HEADLESS" -eq 1 ]; then
    export SSH_AUTH_SOCK="/run/user/$(id -u)/openssh_agent"   # sshd side: see "SSH server" below
else
# Browser bridge: Linux apps open links in the Windows default browser. wslu's 'wslview' does
# this on older Ubuntu releases but is not packaged for every release, so ship a tiny opener.
# It calls the Windows program by full path, which works with appendWindowsPath=false.
mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications"
cat > "$HOME/.local/bin/windows-browser" <<'OPENER'
#!/bin/sh
# Open URLs in the Windows default browser from WSL (written by noeda-setup).
[ $# -gt 0 ] || { echo "usage: windows-browser URL" >&2; exit 2; }
for url in "$@"; do
    /mnt/c/Windows/System32/rundll32.exe url.dll,FileProtocolHandler "$url" >/dev/null 2>&1 &
done
exit 0
OPENER
chmod +x "$HOME/.local/bin/windows-browser"
cat > "$HOME/.local/share/applications/windows-browser.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Windows default browser (from WSL)
Exec=$HOME/.local/bin/windows-browser %u
MimeType=x-scheme-handler/http;x-scheme-handler/https;text/html;
NoDisplay=true
DESKTOP

# Default browser for links from Linux apps (xdg-open, $BROWSER), per --browser.
xdg-mime default "$BROWSER_DESKTOP" x-scheme-handler/http x-scheme-handler/https text/html
mkdir -p "$(dirname "$BROWSER_PREF_FILE")"
printf '%s\n' "$BROWSER_CHOICE" > "$BROWSER_PREF_FILE"
info "links open in: $BROWSER_CHOICE (xdg-open https -> $(xdg-mime query default x-scheme-handler/https))"

# GUI apps started outside a shell (e.g. from the Windows Start menu) get these via systemd.
mkdir -p "$HOME/.config/environment.d"
rm -f "$HOME/.config/environment.d/ssh-agent.conf"   # name used by earlier versions of this script
printf 'SSH_AUTH_SOCK=%s/openssh_agent\nDONT_PROMPT_WSL_INSTALL=1\nBROWSER=%s\n' \
    "/run/user/$(id -u)" "$BROWSER_CMD" > "$HOME/.config/environment.d/noeda.conf"
export SSH_AUTH_SOCK="/run/user/$(id -u)/openssh_agent"
export BROWSER="$BROWSER_CMD"
fi   # not headless

# ---------------------------------------------------------------- git identity
step "Git"
# The Windows Git Credential Manager is gone with appendWindowsPath=false / Git for Windows.
if git config --global --get credential.helper 2>/dev/null | grep -qi 'git-credential-manager\.exe'; then
    git config --global --unset-all credential.helper
    info "removed old Windows Git Credential Manager helper"
fi
git config --global init.defaultBranch main
if [ -z "$(git config --global user.name || true)" ]; then
    read -r -p "  Your name for Git commits: " gname
    git config --global user.name "$gname"
fi
if [ -z "$(git config --global user.email || true)" ]; then
    read -r -p "  Your email for Git commits: " gemail
    git config --global user.email "$gemail"
fi
info "author: $(git config --global user.name) <$(git config --global user.email)>"

# ---------------------------------------------------------------- ssh
step "SSH key and agent"
systemctl --user enable --now ssh-agent.socket >/dev/null 2>&1 || warn "could not enable ssh-agent.socket"
[ -S "$SSH_AUTH_SOCK" ] && info "agent socket: $SSH_AUTH_SOCK" || warn "agent socket not found at $SSH_AUTH_SOCK"
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
    info "creating an SSH key for GitHub. Choose a passphrase (recommended)."
    ssh-keygen -t ed25519 -C "$(git config --global user.email) ($(hostname) $ENV_LABEL)" -f "$HOME/.ssh/id_ed25519"
fi
if ! grep -q '^Host github.com' "$HOME/.ssh/config" 2>/dev/null; then
    printf 'Host github.com\n  AddKeysToAgent yes\n  IdentityFile ~/.ssh/id_ed25519\n' >> "$HOME/.ssh/config"
    chmod 600 "$HOME/.ssh/config"
    info "added github.com entry to ~/.ssh/config"
fi
# Without a working agent (warned above) or if the passphrase prompt fails, carry on: ssh still
# uses ~/.ssh/id_ed25519 directly via the IdentityFile entry, it just asks for the passphrase.
if ! ssh-add -l >/dev/null 2>&1; then
    ssh-add "$HOME/.ssh/id_ed25519" || warn "could not add the SSH key to an agent; Git will ask for its passphrase each time"
fi
touch "$HOME/.ssh/known_hosts"
ssh-keygen -F github.com >/dev/null || ssh-keyscan -t ed25519 github.com 2>/dev/null >> "$HOME/.ssh/known_hosts"

# ---------------------------------------------------------------- ssh server
# For editors that run on the host and connect with Remote-SSH: Windows Cursor/VS Code (WSL), or
# the macOS or Linux host editor (--headless Lima VMs). Their server process starts over a non-interactive SSH
# session, which never reads the ~/.bashrc block (Ubuntu's .bashrc returns early), and noe's
# devcontainer_init.sh mounts whatever SSH_AUTH_SOCK that process has. So sshd sets it for every
# session, from ~/.ssh/environment. File name 10-: sshd keeps the first value it reads, and
# 10- sorts before 50-cloud-init.conf (which can turn password logins on).
SSHD_CONF=/etc/ssh/sshd_config.d/10-noeda.conf
write_ssh_environment() {
    printf 'SSH_AUTH_SOCK=/run/user/%s/openssh_agent\n' "$(id -u)" > "$HOME/.ssh/environment"
    chmod 600 "$HOME/.ssh/environment"
}
if [ "$HEADLESS" -eq 1 ]; then
    step "SSH server (for Remote-SSH from the host)"
    write_ssh_environment
    if [ -d /etc/ssh/sshd_config.d ]; then
        printf '# Managed by noeda-setup/02-install-toolchain.sh\nPermitUserEnvironment SSH_AUTH_SOCK\n' \
            | sudo tee "$SSHD_CONF" >/dev/null
        sudo systemctl reload ssh 2>/dev/null || sudo systemctl reload sshd 2>/dev/null || true
        info "sshd sets SSH_AUTH_SOCK for SSH sessions (~/.ssh/environment)"
    else
        info "no sshd in this VM: SSH_AUTH_SOCK only comes from the ~/.bashrc block"
    fi
    sudo loginctl enable-linger "$USER" && info "systemd user services kept running (linger)"
elif [ "$SSH_SERVER" -eq 1 ]; then
    step "SSH server (127.0.0.1:${SSH_PORT}, for Cursor/VS Code on Windows over Remote-SSH)"
    apt_install openssh-server netcat-openbsd
    write_ssh_environment
    # Only reachable from this PC. Windows editors connect through 'wsl.exe ... nc' (ProxyCommand
    # below), which also starts WSL if it is not running and keeps it running while connected.
    printf '%s\n' "# Managed by noeda-setup/02-install-toolchain.sh - overwritten on every run." \
        "Port ${SSH_PORT}" \
        "ListenAddress 127.0.0.1" \
        "PasswordAuthentication no" \
        "KbdInteractiveAuthentication no" \
        "PermitRootLogin no" \
        "PermitUserEnvironment SSH_AUTH_SOCK" | sudo tee "$SSHD_CONF" >/dev/null
    sudo sshd -t || die "sshd rejected $SSHD_CONF"
    # Ubuntu starts sshd through ssh.socket (port 22). Run the plain service so Port applies.
    if systemctl is-enabled ssh.socket >/dev/null 2>&1; then
        sudo systemctl disable --now ssh.socket >/dev/null 2>&1
    fi
    sudo systemctl enable ssh.service >/dev/null 2>&1
    sudo systemctl restart ssh.service
    ss -ltn 2>/dev/null | grep -q "127.0.0.1:${SSH_PORT} " \
        && info "sshd listening on 127.0.0.1:${SSH_PORT} (keys only)" \
        || warn "sshd does not seem to listen on 127.0.0.1:${SSH_PORT} (check: systemctl status ssh)"
    sudo loginctl enable-linger "$USER" && info "systemd user services kept running (linger)"

    # Windows side: authorize the Windows user's SSH keys, and add a 'noe-wsl' host entry.
    WIN_PROFILE="$(cd /mnt/c && /mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r' || true)"
    WIN_HOME="$( [ -n "$WIN_PROFILE" ] && wslpath -u "$WIN_PROFILE" 2>/dev/null || true)"
    if [ -z "$WIN_HOME" ] || [ ! -d "$WIN_HOME" ]; then
        warn "could not find your Windows profile folder; set up the Windows side by hand (see README)"
    else
        touch "$HOME/.ssh/authorized_keys" && chmod 600 "$HOME/.ssh/authorized_keys"
        found=0
        for pub in "$WIN_HOME"/.ssh/id_*.pub; do
            [ -f "$pub" ] || continue
            found=1
            key="$(awk '{print $1" "$2}' "$pub")"
            if ! grep -qF "$key" "$HOME/.ssh/authorized_keys"; then
                printf '%s windows:%s\n' "$key" "$(basename "$pub")" >> "$HOME/.ssh/authorized_keys"
                info "authorized Windows key $(basename "$pub")"
            fi
        done
        if [ "$found" -eq 0 ]; then
            info "No SSH key in your Windows profile yet. To use Remote-SSH from Windows, run in"
            info "PowerShell:  ssh-keygen -t ed25519   then run this script again."
        fi
        WIN_SSH_CONFIG="$WIN_HOME/.ssh/config"
        mkdir -p "$WIN_HOME/.ssh"
        if ! grep -qE '^Host[[:space:]]+noe-wsl([[:space:]]|$)' "$WIN_SSH_CONFIG" 2>/dev/null; then
            [ ! -s "$WIN_SSH_CONFIG" ] || [ -z "$(tail -c1 "$WIN_SSH_CONFIG")" ] || printf '\r\n' >> "$WIN_SSH_CONFIG"
            printf '%s\r\n' "" "# Added by noeda-setup/02-install-toolchain.sh: Ubuntu in WSL, for Remote-SSH." \
                "Host noe-wsl" \
                "  HostName 127.0.0.1" \
                "  Port ${SSH_PORT}" \
                "  User ${USER}" \
                "  HostKeyAlias noe-wsl" \
                "  ProxyCommand C:\\Windows\\System32\\wsl.exe -d ${WSL_DISTRO_NAME:-Ubuntu} -e nc 127.0.0.1 ${SSH_PORT}" \
                >> "$WIN_SSH_CONFIG"
            info "added host 'noe-wsl' to $WIN_PROFILE\\.ssh\\config"
        fi
    fi
fi

# ---------------------------------------------------------------- github
step "GitHub (gh)"
if ! gh auth status -h github.com >/dev/null 2>&1; then
    info "Sign in to GitHub. Open the URL shown, enter the code, and authorize."
    gh auth login -h github.com --git-protocol ssh --web --skip-ssh-key -s admin:public_key
else
    # Capture first: with pipefail, 'cmd | grep -q' can fail on SIGPIPE even when it matches.
    gh_status="$(gh auth status -h github.com 2>&1 || true)"
    case "$gh_status" in
        *admin:public_key*) ;;
        *) gh auth refresh -h github.com -s admin:public_key ;;
    esac
fi
gh auth setup-git -h github.com    # HTTPS remotes on the host use gh's token
PUB="$(awk '{print $2}' "$HOME/.ssh/id_ed25519.pub")"
keys="$(gh api user/keys --jq '.[].key' 2>/dev/null || true)"
case "$keys" in
    *"$PUB"*) info "SSH key already registered on GitHub" ;;
    *) gh ssh-key add "$HOME/.ssh/id_ed25519.pub" --title "$(hostname) $ENV_LABEL Ubuntu" \
           || warn "could not add the SSH key to GitHub (add it at https://github.com/settings/keys)" ;;
esac
ssh_out="$(ssh -T -o BatchMode=yes git@github.com 2>&1 || true)"   # ssh -T always exits 1 on GitHub
if printf '%s' "$ssh_out" | grep -q 'successfully authenticated'; then
    info "ssh git@github.com: OK"
else
    warn "ssh to GitHub did not authenticate yet (a new key can take a minute)"
fi

# ---------------------------------------------------------------- editors
if [ "$HEADLESS" -eq 0 ]; then
step "Editors"
# WSLg has no desktop keyring by default; without this, VS Code/Cursor warn at every start.
for dir in "$HOME/.vscode" "$HOME/.cursor"; do
    mkdir -p "$dir"
    [ -f "$dir/argv.json" ] || printf '{\n  "password-store": "basic"\n}\n' > "$dir/argv.json"
done
code --install-extension ms-vscode-remote.remote-containers >/dev/null 2>&1 \
    && info "VS Code: Dev Containers extension installed" || warn "VS Code extension install failed"
cursor_ext="$(cursor --list-extensions 2>/dev/null || true)"
case "$cursor_ext" in
    *remote-containers*) info "Cursor: Dev Containers support present" ;;
    *) cursor --install-extension anysphere.remote-containers >/dev/null 2>&1 \
           && info "Cursor: Dev Containers extension installed" || warn "Cursor extension install failed" ;;
esac
fi   # not headless

# ---------------------------------------------------------------- noe checkout
step "noe checkout ($NOE_DIR)"
# .git is a file, not a directory, in a worktree or a bare-repository layout.
if [ -e "$NOE_DIR/.git" ]; then
    if [ "$(git -C "$NOE_DIR" remote get-url origin)" != "$NOE_REPO_SSH" ]; then
        git -C "$NOE_DIR" remote set-url origin "$NOE_REPO_SSH"
        info "origin switched to SSH ($NOE_REPO_SSH)"
    fi
else
    mkdir -p "$(dirname "$NOE_DIR")"
    git clone "$NOE_REPO_SSH" "$NOE_DIR"
fi
git -C "$NOE_DIR" fetch --quiet origin && info "fetch over SSH: OK"

# The working tree that holds dev/versions.env: $NOE_DIR itself, or, when $NOE_DIR is a bare
# repository with worktrees (~/work/noe/.bare, ~/work/noe/main, ...), the worktree on main.
NOE_CHECKOUT="$NOE_DIR"
if [ ! -f "$NOE_CHECKOUT/dev/versions.env" ]; then
    NOE_CHECKOUT="$(git -C "$NOE_DIR" worktree list --porcelain 2>/dev/null \
        | awk '/^worktree /{w=substr($0,10)} $0=="branch refs/heads/main"{print w; exit}')"
fi
VERSIONS_FILE="$NOE_CHECKOUT/dev/versions.env"
[ -n "$NOE_CHECKOUT" ] && [ -f "$VERSIONS_FILE" ] \
    || die "dev/versions.env not found in $NOE_DIR (or a worktree on main). The toolchain versions come from that file."
info "toolchain versions from $VERSIONS_FILE"

# ---------------------------------------------------------------- noe toolchain
# The same tools and pins as noe's dev image (.devcontainer/toolchain/linux/), installed on the VM
# so noe also runs here outside a dev container. noe's own install_toolchain.sh is not used: its
# Linux installers expect an image build (root, a 'vscode' user, /tmp/reqs, /opt/venv).
pin() {   # KEY -> value from dev/versions.env; exits when unset
    local v
    v="$(sed -n "s/^$1=//p" "$VERSIONS_FILE" | tail -n 1 | tr -d "\"' \r")"
    [ -n "$v" ] || die "$1 is not set in $VERSIONS_FILE"
    printf '%s' "$v"
}
NODE_VERSION="$(pin NODE_VERSION)"
PNPM_VERSION="$(pin PNPM_VERSION)"
DAPR_CLI_VERSION="$(pin DAPR_CLI_VERSION)"
DAPR_VERSION="$(pin DAPR_VERSION)"
FGA_CLI_VERSION="$(pin FGA_CLI_VERSION)"
TERRAFORM_VERSION="$(pin TERRAFORM_VERSION)"
PYTHON_VERSION="$(pin PYTHON_VERSION)"
case "$ARCH" in
    amd64|arm64) ;;
    *) die "The noe toolchain has no builds for $ARCH (amd64 and arm64 only)." ;;
esac
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# record_tool NAME WANTED HAD: "present" when nothing changed, else what was installed or replaced.
record_tool() {
    if [ "$3" = "$2" ]; then record "$1" "$2" present
    elif [ -z "$3" ]; then record "$1" "$2" installed
    else record "$1" "$2" "updated (was $3)"; fi
}

step "Node.js $NODE_VERSION and pnpm $PNPM_VERSION"
had="$(node --version 2>/dev/null | sed 's/^v//' || true)"
if [ "$had" != "$NODE_VERSION" ]; then
    node_arch=x64; [ "$ARCH" = arm64 ] && node_arch=arm64
    name="node-v${NODE_VERSION}-linux-${node_arch}.tar.xz"
    curl -fsSL -o "$WORK/$name" "https://nodejs.org/dist/v${NODE_VERSION}/${name}"
    curl -fsSL -o "$WORK/SHASUMS256.txt" "https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt"
    (cd "$WORK" && grep " ${name}\$" SHASUMS256.txt | sha256sum -c --quiet -) || die "Node.js checksum mismatch"
    sudo tar -xJf "$WORK/$name" -C /usr/local --strip-components=1 \
        --exclude=CHANGELOG.md --exclude=README.md --exclude=LICENSE
    hash -r
fi
record_tool node "$NODE_VERSION" "$had"
info "node $(node --version)"
# pnpm through npm, not Corepack, as in noe's image (pnpm 12 no longer ships what Corepack starts).
had="$(pnpm --version 2>/dev/null || true)"
if [ "$had" != "$PNPM_VERSION" ]; then
    sudo /usr/local/bin/npm install -g --no-fund --no-audit "pnpm@${PNPM_VERSION}" >/dev/null
    hash -r
fi
record_tool pnpm "$PNPM_VERSION" "$had"
info "pnpm $(pnpm --version)"

step "Dapr CLI $DAPR_CLI_VERSION and daprd $DAPR_VERSION"
had="$(dapr --version 2>/dev/null | awk '/^CLI version/{print $3}' || true)"
if [ "$had" != "$DAPR_CLI_VERSION" ]; then
    curl -fsSL -o "$WORK/dapr.tar.gz" \
        "https://github.com/dapr/cli/releases/download/v${DAPR_CLI_VERSION}/dapr_linux_${ARCH}.tar.gz"
    mkdir -p "$WORK/dapr" && tar -xzf "$WORK/dapr.tar.gz" -C "$WORK/dapr"
    sudo install -m 0755 "$(find "$WORK/dapr" -type f -name dapr -print -quit)" /usr/local/bin/dapr
    hash -r
fi
record_tool dapr "$DAPR_CLI_VERSION" "$had"
# Slim init: daprd in ~/.dapr/bin, no Docker containers. Copied to /usr/local/bin like noe's image.
had="$("$HOME/.dapr/bin/daprd" --version 2>/dev/null || true)"
if [ "$had" != "$DAPR_VERSION" ]; then
    [ ! -d "$HOME/.dapr" ] || dapr uninstall >/dev/null 2>&1 || true
    dapr init --slim --runtime-version "$DAPR_VERSION"
fi
sudo cmp -s "$HOME/.dapr/bin/daprd" /usr/local/bin/daprd \
    || sudo install -m 0755 "$HOME/.dapr/bin/daprd" /usr/local/bin/daprd
record_tool daprd "$DAPR_VERSION" "$had"

step "OpenFGA CLI $FGA_CLI_VERSION and Terraform $TERRAFORM_VERSION"
had="$(fga version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
if [ "$had" != "$FGA_CLI_VERSION" ]; then
    curl -fsSL -o "$WORK/fga.tar.gz" \
        "https://github.com/openfga/cli/releases/download/v${FGA_CLI_VERSION}/fga_${FGA_CLI_VERSION}_linux_${ARCH}.tar.gz"
    mkdir -p "$WORK/fga" && tar -xzf "$WORK/fga.tar.gz" -C "$WORK/fga"
    sudo install -m 0755 "$(find "$WORK/fga" -type f -name fga -print -quit)" /usr/local/bin/fga
    hash -r
fi
record_tool fga "$FGA_CLI_VERSION" "$had"
had="$(terraform version -json 2>/dev/null | jq -r .terraform_version 2>/dev/null || true)"
if [ "$had" != "$TERRAFORM_VERSION" ]; then
    name="terraform_${TERRAFORM_VERSION}_linux_${ARCH}.zip"
    base="https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}"
    curl -fsSL -o "$WORK/$name" "$base/$name"
    curl -fsSL -o "$WORK/SHA256SUMS" "$base/terraform_${TERRAFORM_VERSION}_SHA256SUMS"
    (cd "$WORK" && grep "  ${name}\$" SHA256SUMS | sha256sum -c --quiet -) || die "Terraform checksum mismatch"
    unzip -q -o "$WORK/$name" terraform -d "$WORK"
    sudo install -m 0755 "$WORK/terraform" /usr/local/bin/terraform
    hash -r
fi
record_tool terraform "$TERRAFORM_VERSION" "$had"

step "pyenv and Python $PYTHON_VERSION"
export PYENV_ROOT="$HOME/.pyenv"
if [ -x "$PYENV_ROOT/bin/pyenv" ]; then
    # Newer pyenv knows newer patch releases, which 'pyenv install 3.12' then picks.
    if [ -d "$PYENV_ROOT/.git" ]; then
        git -C "$PYENV_ROOT" pull --quiet --ff-only || warn "could not update pyenv in $PYENV_ROOT"
    fi
    pyenv_action=present
elif [ -e "$PYENV_ROOT" ]; then
    die "$PYENV_ROOT exists but has no bin/pyenv (left over from a Homebrew pyenv?). Move it aside and run again."
else
    git clone --quiet --depth 1 https://github.com/pyenv/pyenv.git "$PYENV_ROOT"
    pyenv_action=installed
fi
export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init - bash)"
record pyenv "$(pyenv --version | awk '{print $2}')" "$pyenv_action"
# 'pyenv install 3.12' resolves to the newest 3.12 patch; --skip-existing keeps an installed one.
had_pythons="$(pyenv versions --bare)"
pyenv install --skip-existing "$PYTHON_VERSION"
PY_FULL="$(PYENV_VERSION="$PYTHON_VERSION" pyenv exec python -c 'import platform; print(platform.python_version())')"
case $'\n'"$had_pythons"$'\n' in
    *$'\n'"$PY_FULL"$'\n'*) record python "$PY_FULL" present ;;
    *) record python "$PY_FULL" "installed (pyenv build)" ;;
esac
if [ "$(pyenv global)" = system ]; then
    pyenv global "$PYTHON_VERSION"
    info "pyenv global $PYTHON_VERSION"
fi

step "Backend virtualenv (companion_backend/.venv)"
BACKEND="$NOE_CHECKOUT/companion_backend"
VENV="$BACKEND/.venv"
REQS=(requirements.txt requirements_api.txt requirements_dev.txt)   # the set noe's image installs
for req in "${REQS[@]}"; do [ -f "$BACKEND/$req" ] || die "$BACKEND/$req not found"; done
# Every requirements file, so a change in an included one (requirements_voice.txt) also counts.
REQS_HASH="$(cat "$BACKEND"/requirements*.txt | sha256sum | cut -c1-64)"
STAMP="$VENV/.noeda-setup-requirements.sha256"
want_minor="$(printf '%s' "$PYTHON_VERSION" | cut -d. -f1-2)"
venv_minor="$("$VENV/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
venv_action=present
if [ -n "$venv_minor" ] && [ "$venv_minor" != "$want_minor" ]; then
    info "existing venv is Python $venv_minor, not $want_minor: recreating it"
    rm -rf "$VENV"
fi
if [ ! -x "$VENV/bin/python" ]; then
    PYENV_VERSION="$PYTHON_VERSION" pyenv exec python -m venv "$VENV"
    venv_action=created
fi
if [ "$(cat "$STAMP" 2>/dev/null || true)" != "$REQS_HASH" ]; then
    info "installing the backend requirements (several minutes on a first run)..."
    "$VENV/bin/pip" install --quiet --upgrade pip
    req_args=(); for req in "${REQS[@]}"; do req_args+=(-r "$BACKEND/$req"); done
    (cd "$BACKEND" && "$VENV/bin/pip" install --quiet "${req_args[@]}")
    printf '%s\n' "$REQS_HASH" > "$STAMP"
    [ "$venv_action" = created ] || venv_action="requirements updated"
fi
record ".venv" "Python $("$VENV/bin/python" -c 'import platform; print(platform.python_version())')" "$venv_action"

step "Host settings for run_backend.sh"
# Sidecars started on this machine dial the Dapr scheduler by its Compose name.
SCHED_SCRIPT="$BACKEND/scripts/infra/add_dapr_scheduler_host.sh"
if [ -f "$SCHED_SCRIPT" ]; then
    bash "$SCHED_SCRIPT" | sed 's/^/  /' || warn "could not map dapr-scheduler to 127.0.0.1 in /etc/hosts"
fi

# ---------------------------------------------------------------- done
step "Done"
printf '  %-20s %-16s %s\n' COMPONENT VERSION ACTION
printf '  %s\n' "${SUMMARY[@]}"
echo
if [ "$NEEDS_RESTART" -eq 1 ]; then
    if [ "$HEADLESS" -eq 1 ]; then
        warn "Restart the VM so the docker group applies (on the host: limactl stop $VM_NAME && limactl start $VM_NAME)."
    else
        warn "Restart WSL to apply wsl.conf / docker group: in Windows PowerShell run  wsl --shutdown"
        info "then open Ubuntu again."
    fi
fi
LOCAL_RUN="  Or run noe in this $ENV_LABEL directly, outside a dev container (open a new shell first, so pyenv
  and the docker group apply). Postgres, OpenFGA, Redis and Dapr run in Docker and keep their data
  across restarts; keeping their schema in step with the branch you run is up to you:
    cd $NOE_CHECKOUT
    docker compose -f dev/compose.yaml -f dev/compose.cloud.yaml --env-file dev/versions.env up -d
    cd companion_backend
    cp env.examples/.env.example .env      # first time only
    ./run_backend.sh --frontend --bootstrap dev@example.com
  Open http://localhost:5173 and sign in as dev@example.com. The noe docs are the source of truth.
  A dev container and a direct run use the same ports (5173, 8000, 8001, 9090): one at a time."
if [ "$HEADLESS" -eq 1 ]; then
    cat <<EOF
  Next, on the host (macOS or Linux):
    Cursor or VS Code > Remote-SSH: Connect to Host > lima-$VM_NAME
    Open folder $NOE_CHECKOUT
    Ctrl+Shift+P (Cmd+Shift+P) > Dev Containers: Reopen in Container
$LOCAL_RUN
EOF
    exit 0
fi
cat <<EOF
  Next:
    cd $NOE_CHECKOUT
    code .        # or: cursor .
    Ctrl+Shift+P > Dev Containers: Reopen in Container
  Start the editor from this Ubuntu shell, so it inherits SSH_AUTH_SOCK.
EOF
if [ "$SSH_SERVER" -eq 1 ]; then
    cat <<EOF
  Or use Cursor/VS Code installed on Windows: Remote-SSH: Connect to Host > noe-wsl,
  then open $NOE_CHECKOUT and Reopen in Container.
EOF
fi
printf '%s\n' "$LOCAL_RUN"
