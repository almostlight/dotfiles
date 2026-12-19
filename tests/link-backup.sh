#!/usr/bin/env bash
# Exercises deploy.sh's link_item in a throwaway HOME: it must back up what it
# replaces, never lose the original, and never reuse a backup directory between
# two runs. Only the temp sandbox it creates is written to.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
deploy="$repo_root/linux/scripts/deploy.sh"
failures=0

# The helpers are taken from deploy.sh itself, not copied here, so the test
# follows the script when it changes. One-line definitions are matched directly;
# multi-line ones run to the first closing brace in column one.
extract_function() {
    local one_line
    one_line=$(grep -E "^$1\(\) \{.*\}$" "$deploy" || true)
    if [[ -n "$one_line" ]]; then
        printf '%s\n' "$one_line"
    else
        sed -n "/^$1() {/,/^}\$/p" "$deploy"
    fi
}

extract_backup_root() {
    sed -n '/^backup_stamp=/,/^done$/p' "$deploy"
}

eval "$(grep -E "^(RED|GREEN|YELLOW|BLUE|NC)=" "$deploy")"
for name in log_info log_success log_warn log_error link_item; do
    block=$(extract_function "$name")
    if [[ -z "$block" ]]; then
        printf 'Could not find %s() in deploy.sh\n' "$name" >&2
        exit 1
    fi
    eval "$block"
done
backup_block=$(extract_backup_root)
if [[ -z "$backup_block" ]]; then
    printf 'Could not find the backup root block in deploy.sh\n' >&2
    exit 1
fi

check() {
    if [[ "$2" == yes ]]; then
        printf '  pass  %s\n' "$1"
    else
        printf '  FAIL  %s\n' "$1"
        failures=$((failures + 1))
    fi
}

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export HOME="$sandbox/home"
mkdir -p "$HOME/probe/fastfetch" "$sandbox/src/fastfetch"
printf 'user-config\n' > "$HOME/probe/fastfetch/config.jsonc"
# A file named after the directory it lives in: the shape that made cp -a fail
printf 'marker\n' > "$HOME/probe/fastfetch/fastfetch"
printf 'repo-config\n' > "$sandbox/src/fastfetch/config.jsonc"

run_linker() {
    ( eval "$backup_block"
      link_item "$sandbox/src/fastfetch" "$HOME/probe/fastfetch" )
}

run_linker > "$sandbox/run1.log" 2>&1
check "run 1 succeeds" "$([[ $? -eq 0 ]] && echo yes)"

# Put a real directory back where run 1 left its link, so run 2 has something to
# replace. Without this the second run would take the already-linked path on a
# system with working symlinks and never reach the backup code.
rm -rf "$HOME/probe/fastfetch"
mkdir -p "$HOME/probe/fastfetch"
printf 'second-user-config\n' > "$HOME/probe/fastfetch/config.jsonc"
printf 'marker\n' > "$HOME/probe/fastfetch/fastfetch"
run_linker > "$sandbox/run2.log" 2>&1
check "run 2 succeeds despite the same second" "$([[ $? -eq 0 ]] && echo yes)"

roots=$(find "$HOME/.backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
check "two runs got two backup directories (found $roots)" "$([[ $roots -eq 2 ]] && echo yes)"

backed_up=$(find "$HOME/.backup" -name 'config.jsonc' -exec cat {} + 2>/dev/null | sort -u | tr '\n' ' ')
check "run 1's original config preserved ($backed_up)" \
    "$(printf '%s' "$backed_up" | grep -q 'user-config' && echo yes)"
check "run 2's original config preserved" \
    "$(printf '%s' "$backed_up" | grep -q 'second-user-config' && echo yes)"

# A missing source must fail before anything is moved out of the way
mkdir -p "$sandbox/untouched"
printf 'keep-me\n' > "$sandbox/untouched/keep.txt"
if ( eval "$backup_block"
     link_item "$sandbox/does-not-exist" "$sandbox/untouched" ) > /dev/null 2>&1; then
    check "missing source is rejected" no
else
    check "missing source is rejected" yes
fi
check "missing source leaves the target in place" \
    "$([[ -f "$sandbox/untouched/keep.txt" ]] && echo yes)"

exit $(( failures > 0 ? 1 : 0 ))
