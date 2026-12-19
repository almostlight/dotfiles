#!/usr/bin/env bash
# Drives `linux/full.sh --minimal` against stub commands, so the flow that
# linux/minimal.sh used to perform is checked without installing packages,
# enabling services, or writing outside a sandbox HOME.
#
#   bash tests/minimal-flow.sh
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT

bin="$sandbox/bin"
content="$sandbox/content"
home="$sandbox/home"
log="$sandbox/calls.log"
mkdir -p "$bin" "$content" "$home/.cache"

failures=0
pass() { printf '  pass  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
skip() { printf '  skip  %s\n' "$1"; }

# Canary: full.sh wipes ~/.cache on a normal install; --minimal must not.
canary="$home/.cache/canary"
: > "$canary"

# Fixtures served by the wget stub.
printf 'set -g fish_greeting\n' > "$content/config.fish"
printf '{ "logo": { "type": "none" } }\n' > "$content/config.jsonc"
printf 'alias ll ls -l\n' > "$content/alias.fish"
printf 'function fish_prompt; end\n' > "$content/prompt.fish"
printf 'editor backup\n' > "$content/backup.fish~"
printf 'hidden\n' > "$content/.hidden.fish"
cat > "$content/api.json" <<'JSON'
[
  { "name": "alias.fish", "type": "file" },
  { "name": "prompt.fish", "type": "file" },
  { "name": "backup.fish~", "type": "file" },
  { "name": ".hidden.fish", "type": "file" }
]
JSON

stub() {
    local name=$1
    {
        printf '#!/usr/bin/env bash\n'
        printf 'printf "%%s\\n" "%s $*" >> "$STUB_LOG"\n' "$name"
        cat
    } > "$bin/$name"
    chmod +x "$bin/$name"
}

stub wget <<'SH'
out=
url=
for arg in "$@"; do
    case "$arg" in
        --output-document=*) out=${arg#--output-document=} ;;
        http*) url=$arg ;;
    esac
done
case "$url" in
    *api.github.com*) src="$STUB_CONTENT/api.json" ;;
    *) src="$STUB_CONTENT/$(basename "$url")" ;;
esac
if [[ -n "$out" ]]; then
    cp "$src" "$out"
else
    cat "$src"
fi
SH

stub ssh-keygen <<'SH'
case "$*" in
    *" -y"*) printf 'ssh-ed25519 AAAAstub\n'; exit 0 ;;
    *" -A"*) exit 0 ;;
esac
key=
prev=
for arg in "$@"; do
    [[ $prev == -f ]] && key=$arg
    prev=$arg
done
[[ -n "$key" ]] || exit 0
printf 'private key\n' > "$key"
printf 'ssh-ed25519 AAAAstub\n' > "$key.pub"
SH

stub ssh <<'SH'
# GitHub answers an unauthenticated probe with status 1; that is not a failure.
exit 1
SH

stub pacman <<'SH'
exit 0
SH
stub apt-get <<'SH'
exit 0
SH
stub apt <<'SH'
exit 0
SH
stub fish <<'SH'
exit 0
SH
stub dnf <<'SH'
exit 0
SH
stub systemctl <<'SH'
exit 0
SH
stub service <<'SH'
exit 0
SH
stub sshd <<'SH'
exit 0
SH
stub chsh <<'SH'
exit 0
SH
stub sudo <<'SH'
exec "$@"
SH
stub git <<'SH'
exit 0
SH

# /etc/shells must not be touched: report fish as already registered there and
# delegate every other grep to the real one. It logs nothing, so the assertions
# below can read the log as a list of calls made by full.sh alone.
real_grep=$(command -v grep)
{
    printf '#!/usr/bin/env bash\n'
    printf 'for arg in "$@"; do [[ $arg == /etc/shells ]] && exit 0; done\n'
    printf 'exec %q "$@"\n' "$real_grep"
} > "$bin/grep"
chmod +x "$bin/grep"

export STUB_LOG="$log" STUB_CONTENT="$content" HOME="$home"
export PATH="$bin:$PATH"

echo "== minimal install =="
if output=$(bash "$repo_root/linux/full.sh" --minimal < /dev/null 2>&1); then
    pass "full.sh --minimal exits 0"
else
    printf '%s\n' "$output"
    fail "full.sh --minimal exits 0"
fi

fish_config="$home/.config/fish/config.fish"
if [[ -f "$fish_config" ]] && cmp -s "$fish_config" "$content/config.fish"; then
    pass "fish config written"
else
    fail "fish config written"
fi

confd="$home/.config/fish/conf.d"
if [[ -f "$confd/alias.fish" && -f "$confd/prompt.fish" ]]; then
    pass "fish snippets written"
else
    fail "fish snippets written"
fi
if [[ ! -e "$confd/backup.fish~" && ! -e "$confd/.hidden.fish" ]]; then
    pass "editor backups and dotfiles skipped"
else
    fail "editor backups and dotfiles skipped"
fi

fastfetch_config="$home/.config/fastfetch/config.jsonc"
if [[ -f "$fastfetch_config" ]] && cmp -s "$fastfetch_config" "$content/config.jsonc"; then
    pass "fastfetch config written"
else
    fail "fastfetch config written"
fi

if [[ -f "$home/.ssh/id_ed25519" && -f "$home/.ssh/id_ed25519.pub" ]]; then
    pass "ssh key pair created"
else
    fail "ssh key pair created"
fi

# Git Bash on Windows cannot store these bits: 600 reads back as 644 there.
probe="$sandbox/mode-probe"
: > "$probe"
chmod 600 "$probe"
if [[ "$(ls -l "$probe" | cut -c1-10)" != "-rw-------" ]]; then
    skip "ssh key permissions (this filesystem cannot store them)"
elif [[ "$(ls -l "$home/.ssh/id_ed25519" | cut -c1-10)" == "-rw-------" &&
        "$(ls -l "$home/.ssh/id_ed25519.pub" | cut -c1-10)" == "-rw-r--r--" ]]; then
    pass "ssh key permissions"
else
    fail "ssh key permissions"
fi

if "$real_grep" -qE '^(pacman -Sy --noconfirm --needed git openssh fish wget vim|apt-get install -y git openssh-server fish wget vim)$' "$log"; then
    pass "minimal package list installed"
else
    fail "minimal package list installed"
fi
if "$real_grep" -qE 'tailscale| lf ' "$log"; then
    fail "full package list left out"
else
    pass "full package list left out"
fi

if "$real_grep" -qE '^(sshd|systemctl enable --now ssh)' "$log"; then
    pass "ssh server started"
else
    fail "ssh server started"
fi

if "$real_grep" -q '^git ' "$log"; then
    fail "repository not cloned"
else
    pass "repository not cloned"
fi

if [[ -f "$canary" ]]; then
    pass "~/.cache left alone"
else
    fail "~/.cache left alone"
fi

state_file="$home/.local/state/dotfiles-by-almostlight/installed-packages"
if [[ -f "$state_file" ]]; then
    pass "package state file created"
else
    fail "package state file created"
fi

echo "== minimal uninstall =="
home2="$sandbox/home2"
mkdir -p "$home2/.local/state/dotfiles-by-almostlight"
printf 'vim\nwget\n' > "$home2/.local/state/dotfiles-by-almostlight/installed-packages"
: > "$log"
if output=$(HOME="$home2" bash "$repo_root/linux/full.sh" --minimal --uninstall < /dev/null 2>&1); then
    pass "full.sh --minimal --uninstall exits 0"
else
    printf '%s\n' "$output"
    fail "full.sh --minimal --uninstall exits 0"
fi
if "$real_grep" -qE '^(pacman -Rns --noconfirm vim wget|apt remove -y vim wget|dnf remove -y vim wget)$' "$log"; then
    pass "recorded packages removed"
else
    fail "recorded packages removed"
fi
if [[ ! -f "$home2/.local/state/dotfiles-by-almostlight/installed-packages" ]]; then
    pass "package state file cleared"
else
    fail "package state file cleared"
fi

echo "== minimal install with a Linux uname =="
# The runs above take whatever branch this platform implies: MSYS2 here, Linux
# on CI. Stubbing uname exercises the other one too - systemctl instead of sshd,
# chsh instead of a note - so a branch-specific breakage does not first appear
# in CI.
stub uname <<'SH'
printf 'Linux\n'
SH
home3="$sandbox/home3"
mkdir -p "$home3"
: > "$log"
if output=$(HOME="$home3" bash "$repo_root/linux/full.sh" --minimal < /dev/null 2>&1); then
    pass "linux branch exits 0"
else
    printf '%s\n' "$output"
    fail "linux branch exits 0"
fi
if [[ -f "$home3/.config/fish/config.fish" ]]; then
    pass "linux branch writes the fish config"
else
    fail "linux branch writes the fish config"
fi
if "$real_grep" -q '^systemctl enable --now ssh' "$log"; then
    pass "linux branch enables the ssh unit"
else
    fail "linux branch enables the ssh unit"
fi

if [[ $failures -ne 0 ]]; then
    printf '%s\n' "$failures check(s) failed"
    exit 1
fi
