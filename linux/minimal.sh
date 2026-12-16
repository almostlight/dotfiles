#!/usr/bin/env bash
set -Eeuo pipefail

readonly config_url="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fish/config.fish"
readonly fastfetch_config_url="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fastfetch/config.jsonc"
readonly confd_url_prefix="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fish/conf.d"
readonly confd_api_url="https://api.github.com/repos/almostlight/dotfiles/contents/common/home/.config/fish/conf.d?ref=main"
readonly current_user="$(id -un)"
readonly config_path="${HOME}/.config/fish/config.fish"
readonly fastfetch_config_path="${HOME}/.config/fastfetch/config.jsonc"

msys2=0
case "$(uname -s)" in
	MINGW*|MSYS*|CYGWIN*) msys2=1 ;;
esac

if [[ $msys2 -eq 1 ]]; then
	# MSYS2 is single-user: the uid is never 0 and sudo is not available.
	sudo_cmd=()
elif [[ $EUID -eq 0 ]]; then
	sudo_cmd=()
else
	if ! command -v sudo >/dev/null 2>&1; then
		printf 'Error: sudo is required when the script is not run as root.\n' >&2
		exit 1
	fi
	sudo_cmd=(sudo)
fi

run_as_root() {
	"${sudo_cmd[@]}" "$@"
}

if command -v apt-get >/dev/null 2>&1; then
	pm=apt-get
	run_as_root apt-get update
	run_as_root apt-get install -y git openssh-server fish wget vim
	ssh_service=ssh
elif command -v dnf >/dev/null 2>&1; then
	pm=dnf
	run_as_root dnf install -y git openssh-server fish wget vim
	ssh_service=sshd
elif command -v pacman >/dev/null 2>&1; then
	pm=pacman
	# --needed: skip packages that are already installed (a plain -S would
	# reinstall them every run); no -u: an installer must not upgrade the
	# whole system (on MSYS2 that replaces runtime DLLs under running shells).
	run_as_root pacman -Sy --noconfirm --needed git openssh fish wget vim
	ssh_service=sshd
else
	printf 'Error: supported package manager not found (apt-get, dnf, or pacman).\n' >&2
	exit 1
fi

# fastfetch is optional and missing from some distro releases, so install it
# best-effort: an unavailable package must not abort the minimal setup.
case "$pm" in
	apt-get) run_as_root apt-get install -y fastfetch 2>/dev/null || printf 'Warning: fastfetch is not available via apt-get; skipping it.\n' >&2 ;;
	dnf) run_as_root dnf install -y fastfetch 2>/dev/null || printf 'Warning: fastfetch is not available via dnf; skipping it.\n' >&2 ;;
	pacman)
		# fastfetch lives in the ucrt64 repository on MSYS2, not in msys.
		fastfetch_pkg=fastfetch
		if [[ $msys2 -eq 1 ]]; then
			fastfetch_pkg=mingw-w64-ucrt-x86_64-fastfetch
		fi
		run_as_root pacman -S --noconfirm --needed "$fastfetch_pkg" 2>/dev/null || printf 'Warning: fastfetch is not available via pacman; skipping it.\n' >&2
		;;
esac

if [[ $msys2 -eq 1 ]]; then
	# MSYS2 has no service manager; generate host keys and start sshd directly.
	if ! run_as_root ssh-keygen -A 2>/dev/null; then
		printf 'Warning: ssh-keygen -A failed; run "pacman -Syu", restart the terminal, then "ssh-keygen -A".\n' >&2
	fi
	if ! run_as_root sshd 2>/dev/null; then
		printf 'Warning: could not start sshd on MSYS2; run "ssh-keygen -A && sshd" manually.\n' >&2
	fi
elif command -v systemctl >/dev/null 2>&1; then
	run_as_root systemctl enable --now "$ssh_service"
elif command -v service >/dev/null 2>&1; then
	run_as_root service "$ssh_service" start
else
	printf 'Error: cannot start the SSH server; systemctl or service is required.\n' >&2
	exit 1
fi

if [[ $msys2 -eq 1 ]]; then
	# MSYS2 starts its shells from the terminal profile, not from the shell
	# recorded in /etc/passwd, and ships no chsh to change that record anyway.
	printf 'Note: MSYS2 has no login shell to change; start fish from its own terminal profile.\n'
else
	fish_path=$(command -v fish)
	if ! grep -Fxq "$fish_path" /etc/shells 2>/dev/null; then
		printf '%s\n' "$fish_path" | run_as_root tee -a /etc/shells >/dev/null
	fi
	current_shell=
	if command -v getent >/dev/null 2>&1; then
		current_shell=$(getent passwd "$current_user" | cut -d: -f7)
	elif [[ -f /etc/passwd ]]; then
		current_shell=$(awk -F: -v u="$current_user" '$1 == u { print $NF }' /etc/passwd)
	fi
	if [[ -n "$current_shell" && "$current_shell" != "$fish_path" ]]; then
		if command -v chsh >/dev/null 2>&1; then
			run_as_root chsh -s "$fish_path" "$current_user"
		else
			printf 'Warning: chsh is unavailable; leaving the login shell unchanged.\n' >&2
		fi
	fi
fi

mkdir -p "$(dirname "$config_path")"
config_tmp=$(mktemp)
fastfetch_config_tmp=
confd_tmp=
trap 'rm -f "$config_tmp" "$fastfetch_config_tmp" "$confd_tmp"' EXIT
wget --no-verbose --output-document="$config_tmp" "$config_url"
if [[ ! -e "$config_path" ]] || ! cmp -s "$config_tmp" "$config_path"; then
	mv "$config_tmp" "$config_path"
fi

# Deploy every fish snippet from conf.d, skipping editor backups (*~, *.swp, dotfiles).
confd_dir="$(dirname "$config_path")/conf.d"
mkdir -p "$confd_dir"
if confd_json=$(wget -qO- "$confd_api_url"); then
	mapfile -t confd_names < <(printf '%s\n' "$confd_json" | sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' | grep -E '\.fish$' | grep -vE '~$|\.swp$|^\.')
	for confd_name in "${confd_names[@]}"; do
		confd_tmp=$(mktemp)
		wget --no-verbose --output-document="$confd_tmp" "$confd_url_prefix/$confd_name"
		confd_target="$confd_dir/$confd_name"
		if [[ ! -e "$confd_target" ]] || ! cmp -s "$confd_tmp" "$confd_target"; then
			mv "$confd_tmp" "$confd_target"
		else
			rm -f "$confd_tmp"
		fi
		confd_tmp=
	done
else
	printf 'Warning: could not list conf.d via the GitHub API; skipping fish snippets.\n' >&2
fi

# Deploy the fastfetch config even when the binary is not installed yet, so
# it is already in place once fastfetch is available.
mkdir -p "$(dirname "$fastfetch_config_path")"
fastfetch_config_tmp=$(mktemp)
wget --no-verbose --output-document="$fastfetch_config_tmp" "$fastfetch_config_url"
if [[ ! -e "$fastfetch_config_path" ]] || ! cmp -s "$fastfetch_config_tmp" "$fastfetch_config_path"; then
	mv "$fastfetch_config_tmp" "$fastfetch_config_path"
fi

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
key_path="$HOME/.ssh/id_ed25519"
if [[ ! -f "$key_path" ]]; then
	# ssh-keygen can fail to even start (e.g. a missing DLL after a partial
	# MSYS2 upgrade); warn instead of letting set -e kill the script.
	keygen_rc=0
	ssh-keygen -t ed25519 -f "$key_path" -N "" || keygen_rc=$?
	if [[ $keygen_rc -ne 0 ]]; then
		printf 'Warning: ssh-keygen failed with status %d; run "pacman -Syu", restart the terminal, then re-run this script.\n' "$keygen_rc" >&2
	fi
fi
if [[ -f "$key_path" && ! -f "$key_path.pub" ]]; then
	if ! ssh-keygen -y -f "$key_path" > "$key_path.pub"; then
		rm -f "$key_path.pub"
		printf 'Warning: could not derive the public key from %s.\n' "$key_path" >&2
	fi
fi
if [[ -f "$key_path" ]]; then
	chmod 600 "$key_path"
fi
if [[ -f "$key_path.pub" ]]; then
	chmod 644 "$key_path.pub"
fi

if [[ -f "$key_path.pub" ]]; then
	printf '\nYour SSH public key (copy it to GitHub):\n'
	cat "$key_path.pub"
	printf '\nYour GitHub SSH label:\n'
	printf '%s@%s\n' "$(whoami)" "$(hostname)"
	printf '\nAdd both values at https://github.com/settings/ssh/new.\n'

	printf '\nTesting GitHub SSH access:\n'
	ssh_status=0
	ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new git@github.com || ssh_status=$?
	if [[ $ssh_status -ne 0 && $ssh_status -ne 1 ]]; then
		printf 'GitHub SSH test failed with status %d.\n' "$ssh_status" >&2
		exit "$ssh_status"
	fi
else
	printf 'Warning: no SSH public key available; skipping the GitHub SSH test.\n' >&2
fi
