#!/usr/bin/env bash

# ============================================================
# Theme Pack Installer (distro-agnostic)
#
# Extracts the theme/icon archive bundled in this repo
# (themes-and-icons.tar.xz) into the current user's home:
#
#   ~/.icons   → McMojave cursors + BigSur icon themes
#   ~/.themes  → Colloid (Dracula) + BigSur GTK themes
#
# No root required. Existing ~/.icons / ~/.themes are backed
# up with a timestamp before extraction.
#
# NOTE: This script is a newer, AI-generated addition to the
# repo and has not been tested end-to-end. Review it before
# running, and use at your own risk.
# ============================================================

set -euo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

TAR_FILE="$SCRIPT_DIR/themes-and-icons.tar.xz"

# ------------------------------------------------------------
# OUTPUT HELPERS
# ------------------------------------------------------------

info()    { echo -e "\033[34m[INFO]\033[0m $*"; }
success() { echo -e "\033[32m[OK]\033[0m $*"; }
warning() { echo -e "\033[33m[WARN]\033[0m $*"; }
error()   { echo -e "\033[31m[ERROR]\033[0m $*" >&2; }

# ------------------------------------------------------------
# CHECKS
# ------------------------------------------------------------

command -v tar >/dev/null 2>&1 || {
    error "tar is required to extract the theme pack."
    exit 1
}

[[ -f "$TAR_FILE" ]] || {
    error "Theme pack not found next to this script:"
    echo "  $TAR_FILE"
    exit 1
}

if ! tar -tJf "$TAR_FILE" >/dev/null 2>&1; then
    error "Theme pack is corrupt or not a valid tar.xz:"
    echo "  $TAR_FILE"
    exit 1
fi

if [[ "$EUID" -eq 0 ]]; then
    warning "Running as root; themes will install into /root. You probably want to run this as your normal user."
fi

# ------------------------------------------------------------
# BACKUP EXISTING DIRS (mirrors fedora-setup.sh install_zsh)
# ------------------------------------------------------------

stamp="$(date +%s)"

for d in .icons .themes; do
    if [[ -e "$HOME/$d" ]]; then
        info "Backing up existing ~/$d → ~/$d.backup.$stamp"
        mv "$HOME/$d" "$HOME/$d.backup.$stamp"
    fi
done

# ------------------------------------------------------------
# EXTRACT
# ------------------------------------------------------------

info "Extracting theme pack into $HOME..."
tar -xJf "$TAR_FILE" -C "$HOME"

if [[ ! -d "$HOME/.themes" || ! -d "$HOME/.icons" ]]; then
    error "Extraction did not produce ~/.themes and ~/.icons; the pack layout may have changed."
    exit 1
fi

# ------------------------------------------------------------
# SUMMARY
# ------------------------------------------------------------

success "Installed:"
mapfile -t installed < <(tar -tJf "$TAR_FILE" | grep -E '^\.(icons|themes)/[^/]+/?$' | sort -u)
for item in "${installed[@]}"; do
    echo "  ~$item"
done

echo
echo "Locations:"
echo "  ~/.icons   cursor + icon themes (McMojave cursors, BigSur icons)"
echo "  ~/.themes  GTK themes (Colloid Dracula variants + BigSur)"
echo
echo "Apply with GNOME Tweaks, or via gsettings, e.g.:"
echo "  gsettings set org.gnome.desktop.interface gtk-theme 'Colloid-Dark-Dracula'"
echo "  gsettings set org.gnome.desktop.interface cursor-theme 'McMojave-cursors'"
echo "  gsettings set org.gnome.desktop.interface icon-theme 'BigSur-black'"
echo
echo "Done."
