#!/usr/bin/env bash

set -e

if [[ "$EUID" -eq 0 ]]; then
  echo "❌ Do NOT run this script with sudo."
  echo "Run it normally: ./fedora-setup.sh"
  exit 1
fi

# -------------------------------------------------
# FEDORA VERSION DETECTION (works on 43, 44, 45, ...)
# -------------------------------------------------
FEDORA_VER="$(rpm -E %fedora 2>/dev/null || true)"
if [[ ! "$FEDORA_VER" =~ ^[0-9]+$ ]]; then
  echo "❌ This script only supports Fedora. Detected: '${FEDORA_VER}'"
  exit 1
fi

echo "🚀 FEDORA ${FEDORA_VER} SETUP STARTING..."

# -------------------------------------------------
# COMPONENT DEFINITIONS
# -------------------------------------------------
declare -a TAGS=(update rpmfusion nvidia cuda multimedia davinci dev flutter virt flatpak jan gaming git zsh android opencode claude ollama waydroid protonvpn hardware wifi hermes n8n browsers vscode antigravity nvm bloat)
declare -a LABELS=(
  "System update + dnf optimization"
  "RPM Fusion free/nonfree repos"
  "NVIDIA drivers (akmod-nvidia + CUDA)"
  "NVIDIA CUDA toolkit + NCCL"
  "Multimedia: ffmpeg swap + gstreamer + VLC"
  "DaVinci Resolve (prompts for installer path)"
  "Development tools + packages"
  "Flutter SDK + Java"
  "Virtualization (libvirt/KVM)"
  "Flathub"
  "Jan AI assistant (flatpak + GPU access)"
  "Gaming: Steam + MangoHud + gamemode"
  "Git config (prompts for identity)"
  "zsh + autosuggestions + .zshrc"
  "Android SDK (cmdline-tools)"
  "opencode CLI"
  "Claude Code + Claude Desktop"
  "Ollama (LLM runtime, no models pulled)"
  "Waydroid (Android in a container)"
  "Proton VPN (GNOME client)"
  "Hardware tools: ddcutil + brightnessctl + smartmontools"
  "WiFi/kernel tweaks (laptop-specific)"
  "Hermes AI agent (podman, prompts)"
  "n8n workflow runner (podman, prompts)"
  "Google Chrome + Brave"
  "Visual Studio Code"
  "Antigravity"
  "nvm (latest) + Node LTS"
  "Remove bloat (LibreOffice, etc.)"
)
declare -a DEFAULTS=(ON ON OFF OFF OFF OFF OFF OFF OFF ON OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF OFF)

# Tunable install parameters (edit to taste)
ANDROID_CMDLINE_TOOLS_URL="https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip"
ANDROID_PLATFORM="android-36"
ANDROID_BUILD_TOOLS="36.0.0"
PROTONVPN_RELEASE_VER="1.0.4-1"

# -------------------------------------------------
# INTERACTIVE SELECTION (whiptail with fallback)
# -------------------------------------------------
if [[ ! -t 0 || ! -t 1 ]]; then
  echo "❌ This script needs an interactive terminal."
  echo "Run it from a terminal window: ./fedora-setup.sh"
  exit 1
fi

SELECTED=()

have_whiptail=0
if command -v whiptail >/dev/null 2>&1; then
  if [[ -n "$TERM" && "$TERM" != "dumb" ]]; then
    have_whiptail=1
  else
    echo "⚠ TERM is unset or 'dumb' — whiptail can't render; using plain prompts."
  fi
else
  echo "whiptail not found — falling back to plain yes/no prompts."
fi

if [[ "$have_whiptail" -eq 1 ]]; then
  echo "Opening selection menu…"
  args=(--title "Fedora ${FEDORA_VER} Setup" --checklist --separate-output \
    "Select components to install (SPACE toggles, ENTER confirms, ESC cancels):" \
    20 78 14)
  for i in "${!TAGS[@]}"; do
    args+=("${TAGS[$i]}" "${LABELS[$i]}" "${DEFAULTS[$i]}")
  done
  if ! sel="$(whiptail --output-fd 3 "${args[@]}" 3>&1 1>&2 2>&3)"; then
    echo "Setup cancelled."
    exit 0
  fi
  mapfile -t SELECTED <<< "$sel"
  filtered=()
  for item in "${SELECTED[@]}"; do
    item="${item%$'\r'}"
    [[ -n "$item" ]] && filtered+=("$item")
  done
  SELECTED=("${filtered[@]}")
else
  echo ""
  for i in "${!TAGS[@]}"; do
    def="${DEFAULTS[$i]}"
    if [[ "$def" == "ON" ]]; then
      prompt="[Y/n]"
    else
      prompt="[y/N]"
    fi
    read -rp "Install ${LABELS[$i]}? ${prompt} " ans
    case "$ans" in
      "" ) [[ "$def" == "ON" ]] && SELECTED+=("${TAGS[$i]}") ;;
      y|Y|yes|YES ) SELECTED+=("${TAGS[$i]}") ;;
      * ) : ;;
    esac
  done
fi

if [[ "${#SELECTED[@]}" -eq 0 ]]; then
  echo "Nothing selected — nothing to do. Exiting."
  exit 0
fi

# Dependency auto-enable (transitive: cuda→nvidia→rpmfusion, etc.).
has_sel() { printf '%s\n' "${SELECTED[@]}" | grep -qx "$1"; }
add_sel() { SELECTED+=("$1"); echo "ℹ $2"; }

changed=1
while (( changed )); do
  changed=0
  if has_sel nvidia && ! has_sel rpmfusion; then
    add_sel rpmfusion "NVIDIA selected → RPM Fusion enabled automatically."; changed=1
  fi
  if has_sel cuda && ! has_sel nvidia; then
    add_sel nvidia "CUDA selected → NVIDIA drivers enabled automatically."; changed=1
  fi
  if { has_sel multimedia || has_sel gaming; } && ! has_sel rpmfusion; then
    add_sel rpmfusion "Multimedia/gaming selected → RPM Fusion enabled automatically."; changed=1
  fi
  if has_sel jan && ! has_sel flatpak; then
    add_sel flatpak "Jan selected → Flathub enabled automatically."; changed=1
  fi
done

echo ""
echo "Selected: ${SELECTED[*]}"
echo ""

# -------------------------------------------------
# COMPONENTS
# -------------------------------------------------
install_update() {
  sudo dnf upgrade --refresh -y

  # Idempotent dnf.conf tweaks (no duplicate keys on re-runs)
  add_dnf_opt() {
    local key="$1" value="$2"
    if ! grep -q "^${key}=" /etc/dnf/dnf.conf; then
      echo "${key}=${value}" | sudo tee -a /etc/dnf/dnf.conf >/dev/null
    fi
  }
  add_dnf_opt fastestmirror True
  add_dnf_opt max_parallel_downloads 10
  add_dnf_opt defaultyes True
  add_dnf_opt keepcache True
}

install_rpmfusion() {
  if rpm -q rpmfusion-free-release >/dev/null 2>&1; then
    echo "RPM Fusion already installed."
    return
  fi
  sudo dnf install -y \
    "https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VER}.noarch.rpm" \
    "https://download1.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VER}.noarch.rpm"
}

install_nvidia() {
  sudo dnf install -y akmod-nvidia xorg-x11-drv-nvidia-cuda
  sudo systemctl enable --now nvidia-powerd || true
}

install_dev() {
  sudo dnf group install -y development-tools

  sudo dnf install -y \
    git curl wget unzip zip xz \
    gcc make cmake ninja-build pkg-config clang \
    python3 python3-pip python3-virtualenv \
    mesa-libGLU mesa-demos \
    jq tree htop btop nvtop iotop lsof \
    bat neovim fastfetch kitty \
    gnome-tweaks
}

install_browsers() {
  sudo dnf install -y google-chrome-stable --skip-unavailable

  sudo dnf install -y dnf-plugins-core
  sudo curl -fsSLo /etc/yum.repos.d/brave-browser.repo \
    https://brave-browser-rpm-release.s3.brave.com/brave-browser.repo
  sudo dnf install -y brave-browser
}

install_vscode() {
  if ! rpm -q gpg-pubkey --qf "%{SUMMARY}\n" | grep -q "Microsoft"; then
    sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
  fi

  if [[ ! -f /etc/yum.repos.d/vscode.repo ]]; then
    sudo tee /etc/yum.repos.d/vscode.repo > /dev/null <<EOL
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
type=rpm-md
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOL
  fi

  sudo dnf makecache
  sudo dnf install -y code --skip-unavailable
}

install_antigravity() {
  if [[ ! -f /etc/yum.repos.d/antigravity.repo ]]; then
    sudo tee /etc/yum.repos.d/antigravity.repo > /dev/null <<EOL
[antigravity-rpm]
name=Antigravity RPM Repository
baseurl=https://us-central1-yum.pkg.dev/projects/antigravity-auto-updater-dev/antigravity-rpm
enabled=1
gpgcheck=0
EOL
  fi

  sudo dnf makecache
  sudo dnf install -y antigravity --skip-unavailable || true
}

# Always fetch the latest stable nvm release (no hardcoded version).
get_latest_nvm() {
  local tag
  tag="$(curl -fsSL https://api.github.com/repos/nvm-sh/nvm/releases/latest 2>/dev/null \
    | sed -n 's/.*"tag_name": *"\(v[^"]*\)".*/\1/p' | head -1)"
  if [[ -z "$tag" ]]; then
    tag="$(git ls-remote --tags https://github.com/nvm-sh/nvm.git 2>/dev/null \
      | grep -oE 'refs/tags/v[0-9.]+$' | sed 's#refs/tags/##' | sort -V | tail -1)"
  fi
  printf '%s' "$tag"
}

install_nvm() {
  if [[ ! -d "$HOME/.nvm" ]]; then
    local nvm_latest
    nvm_latest="$(get_latest_nvm)"
    if [[ -z "$nvm_latest" ]]; then
      echo "❌ Could not determine the latest nvm release (network error?)."
      exit 1
    fi
    echo "Installing nvm $nvm_latest …"
    curl -o- "https://raw.githubusercontent.com/nvm-sh/nvm/${nvm_latest}/install.sh" | bash
  else
    echo "nvm already installed — fetching latest version."
  fi

  export NVM_DIR="$HOME/.nvm"
  source "$NVM_DIR/nvm.sh"
  nvm install --lts
  nvm use --lts
}

install_virt() {
  sudo dnf install -y @virtualization
  sudo systemctl enable --now libvirtd
  sudo usermod -aG libvirt "$USER"
  sudo usermod -aG kvm "$USER"
}

install_flatpak() {
  flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true
}

install_bloat() {
  sudo dnf remove -y \
    libreoffice* rhythmbox cheese totem \
    simple-scan gnome-contacts gnome-maps gnome-weather || true
}

install_git() {
  sudo dnf install -y git-credential-libsecret --skip-unavailable || true
  git config --global credential.helper libsecret 2>/dev/null || true

  echo ""
  echo "Git identity (leave both blank to skip):"
  read -rp "  git user.name: " GIT_NAME
  read -rp "  git user.email: " GIT_EMAIL
  if [[ -n "$GIT_NAME" && -n "$GIT_EMAIL" ]]; then
    git config --global user.name "$GIT_NAME"
    git config --global user.email "$GIT_EMAIL"
  else
    echo "Skipping git config (blank input)."
  fi
}

install_zsh() {
  sudo dnf install -y zsh util-linux-user zsh-autosuggestions zsh-syntax-highlighting

  if [[ "$SHELL" != "/bin/zsh" ]]; then
    chsh -s /bin/zsh
  fi

  if [[ -f "$HOME/.zshrc" ]]; then
    cp "$HOME/.zshrc" "$HOME/.zshrc.backup.$(date +%s)"
  fi

  cat > "$HOME/.zshrc" <<'EOF'
############################################################
# CYBERPUNK ZSH CONFIG — NETRUNNER EDITION
############################################################

autoload -Uz compinit
compinit
setopt PROMPT_SUBST

HISTFILE=~/.zsh_history
HISTSIZE=20000
SAVEHIST=20000

setopt APPEND_HISTORY
setopt INC_APPEND_HISTORY
setopt SHARE_HISTORY
setopt HIST_IGNORE_ALL_DUPS
setopt HIST_REDUCE_BLANKS
setopt HIST_EXPIRE_DUPS_FIRST

bindkey '^[[A' history-search-backward
bindkey '^[[B' history-search-forward

if [ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]; then
  source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
fi

if [ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]; then
  source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
fi

ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#555555'

zstyle ':completion:*' menu select
zstyle ':completion:*' list-colors ''

autoload -Uz vcs_info
precmd() { vcs_info }
zstyle ':vcs_info:git:*' formats ' %b'

RETVAL='%(?..%F{196}✘ %?%f)'

PROMPT='
%F{45}┌─[%F{46}%n%F{45}@%F{201}%m%F{45}]─[%F{226}%~%F{45}] ${RETVAL} %F{39}${vcs_info_msg_0_}%f
%F{45}└─%F{51}❯ %f'

RPROMPT='%F{240}%*%f'

alias ls="ls --color=auto"
alias ll="ls -lah --color=auto"
alias la="ls -A --color=auto"
alias cat="bat"
alias grep="grep --color=auto"

setopt AUTO_CD
setopt CORRECT
setopt INTERACTIVE_COMMENTS

if command -v fastfetch >/dev/null 2>&1; then
  echo "Your Hacking Machine is online"
fi

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"

if [[ -d "$HOME/.sdks/flutter/bin" ]]; then
  export PATH="$HOME/.sdks/flutter/bin:$PATH"
fi

############################################################
# END OF CONFIG
############################################################

# opencode
export PATH="$HOME/.opencode/bin:$PATH"
export PATH="$HOME/.local/bin:$PATH"
alias uiuxopencode='uipro init --ai opencode'
alias birthdate='date -d "$(sudo stat -c %w /)" +"%B %d, %Y at %l %p %M minutes and %S seconds"'

# android sdk (active once the android component installs it)
if [[ -d "$HOME/.sdks/android/cmdline-tools/latest/bin" ]]; then
  export ANDROID_HOME="$HOME/.sdks/android"
  export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
fi
EOF
}

# -------------------------------------------------
# NVIDIA CUDA TOOLKIT + NCCL
# -------------------------------------------------
install_cuda() {
  local repo="https://developer.download.nvidia.com/compute/cuda/repos/fedora${FEDORA_VER}/x86_64/cuda-fedora${FEDORA_VER}.repo"
  if [[ ! -f "/etc/yum.repos.d/cuda-fedora${FEDORA_VER}.repo" ]]; then
    sudo dnf config-manager --add-repo "$repo" || true
  fi
  if [[ -f "/etc/yum.repos.d/cuda-fedora${FEDORA_VER}.repo" ]]; then
    sudo dnf install -y gcc-c++ cuda-toolkit libnccl libnccl-devel libnccl-static
  fi
}

# -------------------------------------------------
# MULTIMEDIA: ffmpeg swap + gstreamer freeworld + VLC
# -------------------------------------------------
install_multimedia() {
  sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing
  sudo dnf group install -y multimedia
  sudo dnf install -y gstreamer1-plugins-bad-freeworld gstreamer1-plugins-ugly gstreamer1-libav
  flatpak install -y flathub org.videolan.VLC || true
}

# -------------------------------------------------
# DAVINCI RESOLVE (prompts for the .run installer)
# -------------------------------------------------
install_davinci() {
  sudo dnf install -y libxcrypt-compat libcurl libcurl-devel mesa-libGLU fuse fuse-libs p7zip p7zip-plugins
  read -rp "  Path to the DaVinci_Resolve_*.run installer (blank to skip): " RESOLVE_RUN
  if [[ -n "$RESOLVE_RUN" && -f "$RESOLVE_RUN" ]]; then
    chmod +x "$RESOLVE_RUN"
    sudo SKIP_PACKAGE_CHECK=1 "$RESOLVE_RUN" -i
    if [[ -d /opt/resolve/libs ]]; then
      sudo mkdir -p /opt/resolve/libs/disabled-libraries
      sudo mv /opt/resolve/libs/libglib* /opt/resolve/libs/libgio* /opt/resolve/libs/libgmodule* \
        /opt/resolve/libs/disabled-libraries/ || true
    fi
  fi
}

# -------------------------------------------------
# FLUTTER SDK + JAVA
# -------------------------------------------------
install_flutter() {
  sudo dnf install -y java-devel
  if [[ ! -d "$HOME/.sdks/flutter" ]]; then
    git clone -b stable https://github.com/flutter/flutter.git "$HOME/.sdks/flutter"
  else
    git -C "$HOME/.sdks/flutter" pull || true
  fi
}

# -------------------------------------------------
# ANDROID SDK (cmdline-tools)
# -------------------------------------------------
install_android() {
  command -v java >/dev/null 2>&1 || sudo dnf install -y java-devel
  local base="$HOME/.sdks/android"
  local zip="$base/commandlinetools.zip"
  mkdir -p "$base/cmdline-tools"
  curl -fsSL -o "$zip" "$ANDROID_CMDLINE_TOOLS_URL" || true
  if [[ -f "$zip" ]]; then
    unzip -q -o "$zip" -d "$base/cmdline-tools"
    mv "$base/cmdline-tools/cmdline-tools" "$base/cmdline-tools/latest" 2>/dev/null || true
    rm -f "$zip"
    local sdkmanager="$base/cmdline-tools/latest/bin/sdkmanager"
    if [[ -x "$sdkmanager" ]]; then
      yes | "$sdkmanager" --licenses >/dev/null 2>&1 || true
      "$sdkmanager" --install "platform-tools" "platforms;${ANDROID_PLATFORM}" "build-tools;${ANDROID_BUILD_TOOLS}" >/dev/null || true
    fi
  fi
  if [[ -f "$HOME/.zshrc" ]] && ! grep -q "export ANDROID_HOME=" "$HOME/.zshrc"; then
    cat >> "$HOME/.zshrc" <<'EOF'

# android sdk
export ANDROID_HOME="$HOME/.sdks/android"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
EOF
  fi
}

# -------------------------------------------------
# OPENCODE CLI
# -------------------------------------------------
install_opencode() {
  curl -fsSL https://opencode.ai/install | bash
}

# -------------------------------------------------
# CLAUDE CODE + CLAUDE DESKTOP
# -------------------------------------------------
install_claude() {
  curl -fsSL https://claude.ai/install.sh | bash || true
  if [[ ! -f /etc/yum.repos.d/claude-desktop-unofficial.repo ]]; then
    sudo curl -fsSLo /etc/yum.repos.d/claude-desktop-unofficial.repo \
      https://pkg.claude-desktop-debian.dev/rpm/claude-desktop-unofficial.repo || true
  fi
  if [[ -f /etc/yum.repos.d/claude-desktop-unofficial.repo ]]; then
    sudo dnf install -y claude-desktop-unofficial --skip-unavailable || true
  fi
}

# -------------------------------------------------
# OLLAMA (LLM runtime; models pulled manually later)
# -------------------------------------------------
install_ollama() {
  curl -fsSL https://ollama.com/install.sh | sh
}

# -------------------------------------------------
# JAN AI ASSISTANT (flatpak + GPU access)
# -------------------------------------------------
install_jan() {
  flatpak install -y flathub ai.jan.Jan || true
  flatpak override ai.jan.Jan --user --device=all --filesystem=host \
    --socket=wayland --socket=fallback-x11 --share=network || true
}

# -------------------------------------------------
# GAMING: STEAM + MANGOHUD + GAMEMODE
# -------------------------------------------------
install_gaming() {
  sudo dnf install -y steam mangohud gamemode --skip-unavailable
  flatpak install -y flathub org.freedesktop.Platform.VulkanLayer.MangoHud || true
}

# -------------------------------------------------
# PROTON VPN
# -------------------------------------------------
install_protonvpn() {
  local rpm="protonvpn-stable-release-${PROTONVPN_RELEASE_VER}.noarch.rpm"
  curl -fsSL -o "/tmp/$rpm" "https://repo.protonvpn.com/fedora-${FEDORA_VER}-stable/protonvpn-stable-release/$rpm" || true
  if [[ -f "/tmp/$rpm" ]]; then
    sudo dnf install -y "/tmp/$rpm"
    sudo dnf install -y proton-vpn-gnome-desktop
    rm -f "/tmp/$rpm"
  else
    echo "⚠ Could not download Proton VPN release rpm (URL may have changed). Skipping."
  fi
}

# -------------------------------------------------
# WAYDROID (container service left disabled)
# -------------------------------------------------
install_waydroid() {
  sudo dnf install -y waydroid --skip-unavailable || true
  if command -v waydroid >/dev/null 2>&1; then
    sudo systemctl disable waydroid-container.service || true
  fi
}

# -------------------------------------------------
# HARDWARE TOOLS: ddcutil + brightnessctl + smartmontools
# -------------------------------------------------
install_hardware() {
  sudo dnf install -y brightnessctl smartmontools ddcutil lm_sensors --skip-unavailable || true
  sudo modprobe i2c-dev || true
  sudo groupadd --system i2c 2>/dev/null || true
  sudo usermod -aG i2c "$USER" || true
}

# -------------------------------------------------
# WIFI/KERNEL TWEAKS (laptop-specific; default OFF)
# -------------------------------------------------
install_wifi() {
  if [[ ! -f /etc/modprobe.d/iwlwifi.conf ]]; then
    echo "options iwlwifi power_save=0" | sudo tee /etc/modprobe.d/iwlwifi.conf >/dev/null
  elif ! grep -q "power_save=0" /etc/modprobe.d/iwlwifi.conf; then
    echo "options iwlwifi power_save=0" | sudo tee -a /etc/modprobe.d/iwlwifi.conf >/dev/null
  fi
  if [[ ! -f /etc/NetworkManager/conf.d/wifi-powersave.conf ]]; then
    sudo mkdir -p /etc/NetworkManager/conf.d
    sudo tee /etc/NetworkManager/conf.d/wifi-powersave.conf >/dev/null <<'EOF'
[connection]
wifi.powersave=2
EOF
  fi
  sudo systemctl restart NetworkManager || true
  sudo dnf install -y kernel-latest --skip-unavailable || true
  sudo dracut -f --regenerate-all || true
}

# -------------------------------------------------
# HERMES AI AGENT (recommended: podman; prompts)
# -------------------------------------------------
install_hermes() {
  echo ""
  echo "Hermes (an AI agent) is normally installed in the base system,"
  echo "but the recommended way is to run it in a container via podman."
  read -rp "Set up the podman-based Hermes runner in ~/Hermes? [Y/n] " ans
  case "$ans" in
    ""|y|Y|yes|YES)
      mkdir -p "$HOME/Hermes/data"
      chmod 777 "$HOME/Hermes/data" 2>/dev/null || podman unshare chmod 777 "$HOME/Hermes/data" || true
      cat > "$HOME/Hermes/run.sh" <<'HERMES_EOF'
#!/usr/bin/env bash
set -euo pipefail
HERMES_HOME="$HOME/Hermes/data"
IMAGE="docker.io/nousresearch/hermes-agent:latest"
CONTAINER="hermes"
PORT="${HERMES_PORT:-8642}"
run() {
  podman run -it --rm \
    -v "$HERMES_HOME:/opt/data:Z" \
    --shm-size=2g \
    --cap-add=SYS_ADMIN \
    "$IMAGE" "$@"
}
start() {
  mkdir -p "$HERMES_HOME"
  chmod 777 "$HERMES_HOME" 2>/dev/null || podman unshare chmod 777 "$HERMES_HOME" || true
  if podman container exists "$CONTAINER" 2>/dev/null; then
    podman start "$CONTAINER" 2>/dev/null || true
  else
    podman run -d --name "$CONTAINER" --restart unless-stopped \
      -v "$HERMES_HOME:/opt/data:Z" --shm-size=2g --cap-add=SYS_ADMIN \
      -p "$PORT:8642" "$IMAGE" gateway run
  fi
  echo "Hermes gateway: http://localhost:$PORT"
}
stop() { podman stop "$CONTAINER" 2>/dev/null || true; podman rm "$CONTAINER" 2>/dev/null || true; }
status() {
  if podman container exists "$CONTAINER" 2>/dev/null; then
    podman ps -a --filter name="$CONTAINER" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
  else
    echo "Container '$CONTAINER' not created."
  fi
}
case "${1:-help}" in
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  status) status ;;
  logs) podman logs -f "$CONTAINER" ;;
  shell) podman exec -it "$CONTAINER" bash ;;
  chat) podman exec -it "$CONTAINER" hermes "${@:2}" ;;
  pull) podman pull "$IMAGE" ;;
  *) echo "usage: $0 {start|stop|restart|status|logs|shell|chat|pull}" ;;
esac
HERMES_EOF
      chmod +x "$HOME/Hermes/run.sh"
      podman pull "docker.io/nousresearch/hermes-agent:latest" || true
      echo "Hermes runner ready: ~/Hermes/run.sh (start with: ./run.sh start)"
      ;;
    *) echo "Skipping Hermes." ;;
  esac
}

# -------------------------------------------------
# N8N WORKFLOW RUNNER (recommended: podman; prompts)
# -------------------------------------------------
install_n8n() {
  echo ""
  echo "n8n is normally installed in the base system,"
  echo "but the recommended way is to run it in a container via podman."
  read -rp "Set up the podman-based n8n runner in ~/n8n? [Y/n] " ans
  case "$ans" in
    ""|y|Y|yes|YES)
      mkdir -p "$HOME/n8n/data" "$HOME/n8n/.podman/storage" "$HOME/n8n/.podman/run" "$HOME/n8n/.podman/tmp"
      podman unshare chown -R 1000:1000 "$HOME/n8n/data" || true
      cat > "$HOME/n8n/run.sh" <<'N8N_EOF'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$HOME/n8n"
PODROOT="$ROOT/.podman"
data() { podman --root "$PODROOT/storage" --runroot "$PODROOT/run" --tmpdir "$PODROOT/tmp" "$@"; }
start() {
  mkdir -p "$ROOT/data"
  podman unshare chown -R 1000:1000 "$ROOT/data" || true
  if data container exists n8n 2>/dev/null; then
    data start n8n 2>/dev/null || true
  else
    data run -d --name n8n --restart unless-stopped \
      -v "$ROOT/data:/home/node/.n8n" -p 5678:5678 docker.io/n8nio/n8n:latest
  fi
  echo "n8n: http://localhost:5678"
}
stop() { data stop n8n 2>/dev/null || true; }
status() { data ps -a --filter name=n8n; }
health() {
  data ps --filter name=n8n --format '{{.Status}}'
  curl -sf --max-time 10 http://127.0.0.1:5678/ >/dev/null && echo "OK" || echo "no response on :5678"
}
case "${1:-help}" in
  start|up) start ;;
  stop|down) stop ;;
  restart) stop; start ;;
  status) status ;;
  logs) data logs --tail "${2:-200}" n8n ;;
  health) health ;;
  *) echo "usage: $0 {start|stop|restart|status|logs [N]|health}" ;;
esac
N8N_EOF
      chmod +x "$HOME/n8n/run.sh"
      echo "n8n runner ready: ~/n8n/run.sh (start with: ./run.sh start)"
      ;;
    *) echo "Skipping n8n." ;;
  esac
}

# -------------------------------------------------
# RUN SELECTED COMPONENTS IN DEPENDENCY ORDER
# -------------------------------------------------
ORDER=(update rpmfusion nvidia cuda multimedia davinci dev flutter virt flatpak jan gaming git zsh android opencode claude ollama waydroid protonvpn hardware wifi hermes n8n browsers vscode antigravity nvm bloat)
for comp in "${ORDER[@]}"; do
  if printf '%s\n' "${SELECTED[@]}" | grep -qx "$comp"; then
    echo "▶ Installing: $comp"
    install_${comp}
  fi
done

# -------------------------------------------------
# FINAL CLEANUP
# -------------------------------------------------
sudo dnf autoremove -y
sudo dnf clean all

echo ""
echo "🔥 MASTER SETUP COMPLETE"
echo ""
echo "➡ Reboot recommended"
echo "➡ Log out & back in for group + shell changes"
echo ""
echo "Test with:"
echo "  nvidia-smi"
echo "  node -v"
echo "  zsh"
echo ""
echo "🧠 Your Cyber Deck Is Ready."
