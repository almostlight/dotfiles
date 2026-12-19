#!/usr/bin/env bash
# Runs manage_configs in a throwaway HOME, in both directions, and checks that it
# links what it owns, backs up what it replaces, and never touches what it does
# not manage. Only the temp sandbox it creates is written to.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
deploy="$repo_root/linux/scripts/deploy.sh"
failures=0

check() {
    if [[ "$2" == yes ]]; then
        printf '  pass  %s\n' "$1"
    else
        printf '  FAIL  %s\n' "$1"
        failures=$((failures + 1))
    fi
}

# One-line definitions are matched directly, multi-line ones run to the first
# closing brace in column one.
extract_function() {
    local one_line
    one_line=$(grep -E "^$1\(\) \{.*\}$" "$deploy" || true)
    if [[ -n "$one_line" ]]; then
        printf '%s\n' "$one_line"
    else
        sed -n "/^$1() {/,/^}\$/p" "$deploy"
    fi
}

eval "$(grep -E "^(RED|GREEN|YELLOW|BLUE|NC)=" "$deploy")"
for name in log_info log_success log_warn log_error is_own_link link_item \
            manage_directory_contents manage_shared_home_items manage_configs; do
    block=$(extract_function "$name")
    if [[ -z "$block" ]]; then
        printf 'Could not find %s() in deploy.sh\n' "$name" >&2
        exit 1
    fi
    eval "$block"
done

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export HOME="$sandbox/home"

# After HOME is set, so the backup root lands in the sandbox
eval "$(sed -n '/^backup_stamp=/,/^done$/p' "$deploy")"

# A repository tree with two config entries, two home items and one overlay entry
common_home_source="$sandbox/repo/common/home"
common_config_source="$common_home_source/.config"
linux_config_source="$sandbox/repo/linux/home/.config/graphical"
mkdir -p "$common_config_source/fastfetch" "$common_config_source/fish" \
         "$linux_config_source/sway"
printf 'repo-ff\n'  > "$common_config_source/fastfetch/config.jsonc"
printf 'repo-fish\n' > "$common_config_source/fish/config.fish"
printf 'repo-vim\n'  > "$common_home_source/.vimrc"
printf 'repo-ideavim\n' > "$common_home_source/.ideavimrc"
printf 'repo-sway\n' > "$linux_config_source/sway/config"

# What the user already has: one entry the deployer replaces, one it must ignore
mkdir -p "$HOME/.config/fish" "$HOME/.config/keepme"
printf 'user-fish\n' > "$HOME/.config/fish/config.fish"
printf 'keep-me\n'   > "$HOME/.config/keepme/keep.txt"

# Can this platform make real links? Git Bash without winsymlinks copies instead
probe_target="$sandbox/probe-link"
ln -s "$common_config_source/fish" "$probe_target" 2>/dev/null || true
if [[ -L "$probe_target" ]]; then
    real_links=yes
else
    real_links=no
fi
rm -rf "$probe_target"

DOTFILES_HEADLESS=true
manage_configs link > "${LINK_LOG:-$sandbox/link.log}" 2>&1
check "link run succeeds" "$([[ $? -eq 0 ]] && echo yes)"

check "managed config entry is in place" \
    "$([[ -e "$HOME/.config/fastfetch" ]] && echo yes)"
check "managed home item is in place" \
    "$([[ -e "$HOME/.vimrc" ]] && echo yes)"
check "the replaced config was backed up" \
    "$(grep -rl 'user-fish' "$HOME/.backup" >/dev/null 2>&1 && echo yes)"
check "an unmanaged directory is left alone" \
    "$([[ -f "$HOME/.config/keepme/keep.txt" ]] && echo yes)"
if [[ $real_links == yes ]]; then
    check "the shared entry is a link to the repository" \
        "$(is_own_link "$HOME/.config/fish" "$common_config_source/fish" && echo yes)"
    DOTFILES_HEADLESS=false
    manage_configs link > "${OVERLAY_LOG:-$sandbox/overlay.log}" 2>&1
    check "the graphical overlay is linked when not headless" \
        "$([[ -e "$HOME/.config/sway" ]] && echo yes)"
    DOTFILES_HEADLESS=true
else
    printf '  skip  link assertions need symlink support\n'
fi

manage_configs unlink > "${UNLINK_LOG:-$sandbox/unlink.log}" 2>&1
check "unlink run succeeds" "$([[ $? -eq 0 ]] && echo yes)"
check "unlink leaves the unmanaged directory alone" \
    "$([[ -f "$HOME/.config/keepme/keep.txt" ]] && echo yes)"
if [[ $real_links == yes ]]; then
    check "unlink removes the managed link" \
        "$([[ ! -e "$HOME/.config/fish" ]] && echo yes)"
    check "unlink removes the managed home item" \
        "$([[ ! -e "$HOME/.vimrc" ]] && echo yes)"
else
    printf '  skip  unlink assertions need symlink support\n'
fi

exit $(( failures > 0 ? 1 : 0 ))
