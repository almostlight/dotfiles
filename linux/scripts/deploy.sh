#!/bin/bash
set -Eeuo pipefail

# MSYS2 runs on Windows: it has no systemd, no sudo and no Linux desktop. The
# symlinking below works unchanged, so only the graphical overlay and the
# root-owned services are skipped there.
msys2=0
case "$(uname -s)" in
	MINGW*|MSYS*|CYGWIN*) msys2=1 ;;
esac

# WSL has no desktop session of its own and, unless the client enables it, no
# systemd either. It is detected the same way full.sh detects it so running this
# script directly on WSL behaves like the installer does.
wsl=0
if [[ -n "${WSL_DISTRO_NAME:-}" || -n "${WSL_INTEROP:-}" ]]; then
	wsl=1
elif [[ -r /proc/sys/kernel/osrelease ]] && grep -qi microsoft /proc/sys/kernel/osrelease; then
	wsl=1
elif [[ -r /proc/version ]] && grep -qi microsoft /proc/version; then
	wsl=1
fi

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() { echo -e "${BLUE}[I]${NC} $1"; }
log_success() { echo -e "${GREEN}[S]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[W]${NC} $1"; }
log_error() { echo -e "${RED}[E]${NC} $1"; }

# Git config
git config --global alias.co checkout
git config --global alias.br branch
git config --global alias.ci commit
git config --global alias.st status
git config --global alias.al 'add --all'
git config --global alias.unstage 'reset HEAD --'
git config --global alias.last 'log -1 HEAD'
git config --global alias.visual '!gitk'
log_info "Git aliases configured"

repo_root="$(dirname "$(realpath -s "$0")")/../.."
script_dir=$(dirname "$(realpath -s "$0")")
theme_dir="$repo_root/common/themes"
# Shared with the Windows setup: .config/, .vimrc, .ideavimrc and .vim/.
# Deployed first, so the Linux overlay can replace same-named items.
common_home_source="$repo_root/common/home"
common_config_source="$common_home_source/.config"
# Linux-only overlay, layered on top of the shared configuration
linux_config_source="$repo_root/linux/home/.config/graphical"
# One backup directory per run. A date alone is not enough: a second run in the
# same day wrote its copy inside the first one's, and cp then failed trying to
# replace a file with a directory.
backup_stamp=$(date +%Y-%m-%d_%H-%M-%S)
backup_root="$HOME/.backup/$backup_stamp"
backup_suffix=1
while [[ -e "$backup_root" ]]; do
    backup_root="$HOME/.backup/${backup_stamp}_$backup_suffix"
    backup_suffix=$((backup_suffix + 1))
done

# MSYS2 has no sway, waybar or Plasma; the overlay and the themes it feeds
# would only add dangling links, so treat it like a headless install.
if [[ $msys2 -eq 1 ]]; then
    export DOTFILES_HEADLESS=true
    log_info "MSYS2 detected - deploying the headless configuration"
elif [[ $wsl -eq 1 ]]; then
    # WSLg carries single clients, but there is no session to run sway, waybar or
    # Plasma in, so the graphical overlay would only add dangling links.
    export DOTFILES_HEADLESS=true
    log_info "WSL detected - deploying the headless configuration"
fi

for source_dir in "$common_home_source" "$common_config_source"; do
    if [[ ! -d "$source_dir" ]]; then
        log_error "Error: Source directory not found: $source_dir" >&2
        exit 1
    fi
done

if [[ "${DOTFILES_HEADLESS:-false}" != true && ! -d "$linux_config_source" ]]; then
    log_error "Error: Source directory not found: $linux_config_source" >&2
    exit 1
fi


# True when the target already is a link to exactly this source. The installer
# and the uninstaller both need the test, so it lives in one place.
is_own_link() {
    local target="$1"
    local source="$2"
    [[ -L "$target" ]] && [[ "$(readlink -f "$target")" == "$(readlink -f "$source")" ]]
}

link_item() {
    local source_item="$1"
    local target="$2"
    local itemname
    itemname=$(basename "$source_item")
    # Checked before the backup below: `ln -sf` happily creates a dangling link
    # on Linux, so without this the target would be moved away for nothing.
    if [[ ! -e "$source_item" && ! -L "$source_item" ]]; then
        log_error "Source does not exist: $source_item" >&2
        return 1
    fi
    if is_own_link "$target" "$source_item"; then
        log_info "$itemname is already linked at $target"
        return 0
    fi
    # Backup existing file/directory
    local backup_path=""
    if [[ -e "$target" || -L "$target" ]]; then
        # The path below the per-run backup root mirrors the target, so an item
        # name keeps its meaning in the backup
        backup_path="$backup_root/${target#"$HOME"/}"

        mkdir -p "$(dirname "$backup_path")"
        log_info "Backing up existing $itemname to $backup_path"
        # Moved, not copied: the path cannot collide now, and a copy would have to
        # be deleted below anyway, leaving a window where both copies exist
        if ! mv -- "$target" "$backup_path"; then
            log_error "Could not move the existing $itemname out of the way" >&2
            return 1
        fi
    fi
    # Remove existing item before creating symlink
    rm -rf "$target"
    # Create parent directory if it doesn't exist
    mkdir -p "$(dirname "$target")"
    # Create symbolic link
    if ln -sf "$source_item" "$target"; then
        log_success "$itemname linked successfully to $target"
    else
        log_error "Failed to link $itemname" >&2
        # Put the original back rather than leave the user without a config
        if [[ -n "$backup_path" && ! -e "$target" && ! -L "$target" ]]; then
            mv -- "$backup_path" "$target" &&
                log_warn "Restored the original $itemname from $backup_path"
        fi
        return 1
    fi
}


link_directory_contents() {
    manage_directory_contents link "$@"
}

# Walks one source tree and either links every entry into the target or removes
# the links it owns. Both directions share the walk, so the uninstaller cannot
# drift away from the installer.
manage_directory_contents() {
    local action="$1"
    local source_dir="$2"
    local target_base="$3"

    if [[ "$action" != unlink && ! -d "$source_dir" ]]; then
        log_error "Source directory not found: $source_dir" >&2
        return 1
    fi
    local old_shopt item itemname target
    old_shopt=$(shopt -p dotglob nullglob 2>/dev/null || true)
    shopt -s dotglob nullglob
    mkdir -p "$target_base"

    for item in "$source_dir"/*; do
        [[ -e "$item" ]] || continue
        itemname=$(basename "$item")
        [[ "$itemname" == ".git" ]] && continue
        target="$(realpath -m "$target_base")/$itemname"
        if [[ "$action" == link ]]; then
            link_item "$item" "$target"
        elif is_own_link "$target" "$item"; then
            rm -f -- "$target"
        else
            log_warn "Skipping unmanaged target: $target"
        fi
    done
    eval "$old_shopt" 2>/dev/null || true
}

# The three home items that sit beside .config rather than inside it
manage_shared_home_items() {
    local action="$1"
    local item source target
    for item in .vimrc .ideavimrc .vim; do
        source="$common_home_source/$item"
        target="$HOME/$item"
        if [[ "$action" == link ]]; then
            # An if, not `[[ ... ]] && link_item`: a missing item must be skipped,
            # and a failing test as the last command of the body ends the run
            # under set -e
            if [[ -e "$source" ]]; then
                link_item "$source" "$target"
            fi
        elif is_own_link "$target" "$source"; then
            rm -f -- "$target"
        fi
    done
}

# Deploys or removes the whole configuration: the shared tree first, then the
# graphical overlay unless this is a headless install
manage_configs() {
    local action="$1"
    manage_directory_contents "$action" "$common_config_source" "$HOME/.config"
    manage_shared_home_items "$action"

    if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
        manage_directory_contents "$action" "$linux_config_source" "$HOME/.config"
    fi
}

restore_latest_backup() {
    local backup_dir
    backup_dir=$(find "$HOME/.backup" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null \
        | sort -nr | awk 'NR == 1 { sub(/^[^ ]+ /, ""); print }')

    if [[ -z "$backup_dir" ]]; then
        log_warn "No backup found to restore"
        return 0
    fi

    log_info "Restoring backup from $backup_dir"
    cp -a "$backup_dir/." "$HOME/"
}

deploy_windows_terminal_theme() {
    local scheme_file="$theme_dir/navy-gold/windows-terminal-navy-gold.json"
    [[ -f "$scheme_file" ]] || scheme_file="$theme_dir/navy-gold/windows-terminal.json"
    local win_user settings tmp
    win_user=$(cmd.exe /c 'echo %USERNAME%' 2>/dev/null | tr -d '\r' || true)
    if [[ -z "$win_user" ]]; then
        log_info "Not running under WSL — skipping Windows Terminal scheme"
        return 0
    fi
    settings="/mnt/c/Users/$win_user/AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json"
    if [[ ! -f "$settings" ]]; then
        log_info "Windows Terminal settings.json not found — skipping"
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        log_warn "jq not installed — skipping Windows Terminal scheme merge"
        return 0
    fi
    cp -a "$settings" "$settings.bak.$backup_stamp"
    tmp=$(mktemp)
    if jq --slurpfile pal "$scheme_file" \
        '.schemes = (((.schemes // []) | map(select(((.name // "") | startswith("Navy Gold")) | not))) + $pal[0])' \
        "$settings" > "$tmp" 2>/dev/null; then
        mv "$tmp" "$settings"
        log_success "Navy Gold scheme added to Windows Terminal (backup: $settings.bak.$backup_stamp)"
    else
        rm -f "$tmp"
        log_warn "settings.json is not plain JSON (comments?) — add the scheme manually from $scheme_file"
    fi
}

install_vscode_theme() {
    # VSCode's extension scanner does not reliably follow symlinks and, under
    # Remote-WSL, reads ~/.vscode-server/extensions — not ~/.vscode/extensions.
    # So install a real copy into every extensions dir that exists.
    local src="$theme_dir/navy-gold/vscode-navy-gold"
    [[ -d "$src" ]] || src="$theme_dir/navy-gold/vscode-theme"
    local installed=false
    local target_dir target
    for target_dir in "$HOME/.vscode-server/extensions" "$HOME/.vscode/extensions"; do
        if [[ -d "$target_dir" ]]; then
            target="$target_dir/almostlight.navy-gold-theme"
            if [[ -e "$target" || -L "$target" ]]; then
                rm -rf -- "$target"
            fi
            if cp -a "$src" "$target"; then
                log_success "Navy Gold VSCode theme installed to $target"
                installed=true
            else
                log_error "Failed to install Navy Gold theme to $target" >&2
            fi
        fi
    done
    if [[ "$installed" != true ]]; then
        log_info "No VSCode extensions directory found — skipping VSCode theme"
    fi
}

remove_vscode_theme() {
    local target_dir target
    for target_dir in "$HOME/.vscode-server/extensions" "$HOME/.vscode/extensions"; do
        for target in "$target_dir/almostlight.navy-gold-theme" "$target_dir/navy-gold-theme"; do
            if [[ -e "$target" || -L "$target" ]]; then
                rm -rf -- "$target"
                log_success "Navy Gold VSCode theme removed from $target"
            fi
        done
    done
}

remove_windows_terminal_theme() {
    local win_user settings tmp
    win_user=$(cmd.exe /c 'echo %USERNAME%' 2>/dev/null | tr -d '\r' || true)
    [[ -z "$win_user" ]] && return 0
    settings="/mnt/c/Users/$win_user/AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json"
    [[ -f "$settings" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    tmp=$(mktemp)
    if jq '(.schemes // []) |= map(select(((.name // "") | startswith("Navy Gold")) | not)) | if ((.schemes // []) | length) == 0 then del(.schemes) else . end' \
        "$settings" > "$tmp" 2>/dev/null; then
        mv "$tmp" "$settings"
        log_success "Navy Gold scheme removed from Windows Terminal"
    else
        rm -f "$tmp"
    fi
}

if [[ "${1:-}" == --uninstall ]]; then
    if [[ $msys2 -eq 0 ]]; then
        systemctl --user disable --now spotifyd.service espanso.service 2>/dev/null || true
    fi
    manage_configs unlink
    if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
        manage_directory_contents unlink "$theme_dir/gruvbox-plus-kde/plasma/desktoptheme" "$HOME/.local/share/plasma/desktoptheme"
        manage_directory_contents unlink "$theme_dir/gruvbox-plus-kde/plasma/look-and-feel" "$HOME/.local/share/plasma/look-and-feel"
        manage_directory_contents unlink "$theme_dir/gruvbox-plus-kde/color-schemes" "$HOME/.local/share/color-schemes"
        manage_directory_contents unlink "$theme_dir/gruvbox-plus-kde/color-scheme" "$HOME/.local/share/color-schemes"
        manage_directory_contents unlink "$theme_dir/gruvbox-plus-icon-pack" "$HOME/.local/share/icons"
        remove_vscode_theme
        remove_windows_terminal_theme
    fi
    if [[ $msys2 -eq 0 ]]; then
        sudo rm -f /usr/bin/spotifyd
    fi
    restore_latest_backup
    log_success "Dotfiles configuration removed and latest backup restored"
    exit 0
fi

# Make scripts executable
if [[ -d "$HOME/.config/sway/scripts" ]]; then
    chmod +x "$HOME/.config/sway/scripts"/*
fi
# Setup Spotifyd and desktop services
if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
    if ! command -v spotifyd >/dev/null 2>&1; then
        bash "$script_dir/spotifyd.sh" && \
            log_success "Spotifyd installed"
    fi
fi
# Link configs
manage_configs link
# Link themes
if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
    # Update the themes submodule to the newest commit of its remote; the checkout
    # otherwise stays on the commit pinned by this repository
    if [[ -e "$theme_dir/.git" ]]; then
        if git -C "$theme_dir" fetch --depth 1 origin HEAD >/dev/null 2>&1 \
            && git -C "$theme_dir" checkout --detach FETCH_HEAD >/dev/null 2>&1; then
            log_info "Themes updated to $(git -C "$theme_dir" rev-parse --short HEAD)"
        else
            log_warn "Could not update $theme_dir to its newest commit; using the pinned one"
        fi
    fi
    # Check out the themes submodule's own nested submodules (gruvbox-plus-kde, gruvbox-plus-icon-pack)
    git -C "$theme_dir" submodule update --init --recursive \
        || log_warn "Could not init nested submodules in $theme_dir"
    if [[ -d "$theme_dir/gruvbox-plus-kde/plasma/desktoptheme" ]]; then
        link_directory_contents "$theme_dir/gruvbox-plus-kde/plasma/desktoptheme/" "$HOME/.local/share/plasma/desktoptheme/"
    fi
    if [[ -d "$theme_dir/gruvbox-plus-kde/plasma/look-and-feel" ]]; then
        link_directory_contents "$theme_dir/gruvbox-plus-kde/plasma/look-and-feel/" "$HOME/.local/share/plasma/look-and-feel/"
    fi
    if [[ -d "$theme_dir/gruvbox-plus-kde/color-schemes" ]]; then
        link_directory_contents "$theme_dir/gruvbox-plus-kde/color-schemes/" "$HOME/.local/share/color-schemes/"
    elif [[ -d "$theme_dir/gruvbox-plus-kde/color-scheme" ]]; then
        link_directory_contents "$theme_dir/gruvbox-plus-kde/color-scheme/" "$HOME/.local/share/color-schemes/"
    fi
    if [[ -d "$theme_dir/gruvbox-plus-icon-pack" ]]; then
        link_directory_contents "$theme_dir/gruvbox-plus-icon-pack/" "$HOME/.local/share/icons/"
    fi
    # Default wallpaper / lockscreen background shipped in the themes repo
    if [[ -e "$theme_dir/navy-gold/default.png" ]]; then
        link_item "$theme_dir/navy-gold/default.png" "$HOME/.config/wallpaper"
    elif [[ -e "$theme_dir/wallpaper" ]]; then
        link_item "$theme_dir/wallpaper" "$HOME/.config/wallpaper"
    fi
    if [[ -e "$theme_dir/navy-gold/default_lock.png" ]]; then
        link_item "$theme_dir/navy-gold/default_lock.png" "$HOME/.config/default_lock"
    elif [[ -e "$theme_dir/default_lock" ]]; then
        link_item "$theme_dir/default_lock" "$HOME/.config/default_lock"
    fi
    # Navy Gold: VSCode extension (installed into every existing extensions dir,
    # including ~/.vscode-server/extensions used by Remote-WSL)
    if [[ -d "$theme_dir/navy-gold/vscode-navy-gold" || -d "$theme_dir/navy-gold/vscode-theme" ]] \
        && { command -v code >/dev/null 2>&1 || command -v codium >/dev/null 2>&1 \
            || [[ -d "$HOME/.vscode" ]] || [[ -d "$HOME/.vscode-server" ]]; }; then
        install_vscode_theme
    fi
    # Navy Gold: Windows Terminal color scheme (WSL only)
    if [[ -f "$theme_dir/navy-gold/windows-terminal-navy-gold.json" || -f "$theme_dir/navy-gold/windows-terminal.json" ]]; then
        deploy_windows_terminal_theme
    fi
fi
# System configuration
if [[ $msys2 -eq 1 ]]; then
    # No systemd, no sudo and no tesseract data directory under MSYS2; the
    # Windows tools that need pol.traineddata are installed by setup.ps1.
    log_info "MSYS2: skipping services, Tailscale and the tesseract data install"
elif [[ ! -d /run/systemd/system ]]; then
    # WSL without systemd enabled, a container, or another init system: every
    # systemctl and tailscale call below would fail, and set -e would end the
    # whole deploy on the first one.
    log_info "systemd is not running - skipping services, Tailscale and the tesseract data install"
else
    if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
        systemctl --user enable spotifyd.service
        systemctl --user enable espanso.service
    fi
    log_info "Setting up Tailscale"
    sudo systemctl enable --now tailscaled.service
    sudo tailscale set --operator=$USER && \
        log_success "Tailscale setup complete"
    sudo systemctl enable --now systemd-timesyncd.service
    sudo cp "$script_dir/pol.traineddata" /usr/share/tesseract/tessdata/

    sudo systemctl daemon-reload
    if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
        if command -v xhost >/dev/null 2>&1; then
            sudo xhost +SI:localuser:root
        else
            log_info "xhost not installed (Wayland-only setup?) — skipping"
        fi
        systemctl --user daemon-reload
    fi
fi
log_info "Setup completed successfully"
# logout to apply changes
if [[ "${DOTFILES_HEADLESS:-false}" != true ]]; then
    if pgrep -x startplasma-wayland >/dev/null 2>&1; then
        killall startplasma-wayland
    else
        log_info "startplasma-wayland not running — skipping logout"
    fi
fi
