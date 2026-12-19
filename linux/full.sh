#!/bin/bash
set -Eeuo pipefail

# Options mirror linux/minimal.sh, which is now a wrapper around --minimal:
#   --minimal    CLI-only install, nothing cloned, deploy.sh not run
#   --install    skip the install/remove prompt
#   --uninstall  remove what this script recorded it installed
#   --help       print usage
minimal=0
forced_action=
for arg in "$@"; do
	case "$arg" in
		-m|--minimal) minimal=1 ;;
		-i|--install) forced_action=install ;;
		-r|--uninstall) forced_action=remove ;;
		-h|--help)
			printf 'Usage: %s [--minimal] [--install|--uninstall]\n\n' "$(basename "$0")"
			printf '  --minimal    Install the CLI-only setup: git, wget, vim, fish, an SSH\n'
			printf '               server, the fish and fastfetch configuration, and an\n'
			printf '               ed25519 SSH key. Nothing is cloned and deploy.sh does\n'
			printf '               not run.\n'
			printf '  --install    Do not ask whether to install or remove.\n'
			printf '  --uninstall  Remove the packages the previous install recorded.\n'
			printf '  --help       Print this text.\n'
			exit 0
			;;
		*)
			printf 'Unknown argument: %s\n' "$arg" >&2
			printf 'Try --help.\n' >&2
			exit 2
			;;
	esac
done

apt_common_pkg_list="git curl jq tailscale vim lf unzip openssh-server build-essential fastfetch trash-cli tesseract-ocr wget fish"
apt_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fonts-firacode"
pacman_common_pkg_list="git curl jq tailscale vim lf unzip openssh base-devel fastfetch trash-cli tesseract wget fish"
pacman_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fira-code-fonts"
dnf_common_pkg_list="git curl jq tailscale vim lf unzip openssh base-devel fastfetch trash-cli tesseract wget fish"
dnf_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fira-code-fonts"

# --minimal installs a short CLI-only list and never reads the lists above or
# windows/msys-packages.txt, because it does not clone the repository.
apt_minimal_pkg_list="git openssh-server fish wget vim"
dnf_minimal_pkg_list="git openssh-server fish wget vim"
pacman_minimal_pkg_list="git openssh fish wget vim"
# The MSYS2 packages live in windows/msys-packages.txt, which the Windows setup
# also installs. That file ships in the repository, so MSYS2 clones first and
# installs afterwards; see msys2_pkg_file below.

msys2=0
case "$(uname -s)" in
	MINGW*|MSYS*|CYGWIN*) msys2=1 ;;
esac

# WSL identifies itself in the environment on both generations and in the kernel
# release string; the files are checked too, because a wrapper or a non-login
# shell can drop the variables. Detection replaces the question that used to be
# asked, so the answer has to be reliable.
wsl=0
if [[ -n "${WSL_DISTRO_NAME:-}" || -n "${WSL_INTEROP:-}" ]]; then
	wsl=1
elif [[ -r /proc/sys/kernel/osrelease ]] && grep -qi microsoft /proc/sys/kernel/osrelease; then
	wsl=1
elif [[ -r /proc/version ]] && grep -qi microsoft /proc/version; then
	wsl=1
fi

# MSYS2 is single-user and ships no sudo; its pacman runs as the invoking user.
# Every privileged command goes through run_as_root, so the rest of the script
# stays identical on Linux, where the same calls need sudo.
if [[ $msys2 -eq 1 || $EUID -eq 0 ]]; then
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

current_user=$(id -un)
git_dir="$HOME/github"
target_path="$git_dir/dotfiles_by_almostlight"
msys2_pkg_file="$target_path/windows/msys-packages.txt"
repo_ssh_url="git@github.com:almostlight/dotfiles.git"
repo_https_url="https://github.com/almostlight/dotfiles.git"
themes_https_url="https://github.com/almostlight/themes.git"
state_dir="$HOME/.local/state/dotfiles-by-almostlight"
shell_state_file="$state_dir/login-shells"
package_state_file="$state_dir/installed-packages"

update_repository() {
	local had_local_changes=false
	
	if [[ -n "$(git status --porcelain)" ]]; then
		had_local_changes=true
		printf 'Local changes found; preserving them while updating the repository...\n'
		if ! git stash push --include-untracked -m "full.sh preserve local changes"; then
			printf 'Could not preserve local changes; aborting repository update.\n' >&2
			return 1
		fi
	fi

	if ! git pull --rebase; then
		if [[ "$had_local_changes" == true ]]; then
			git stash pop || true
		fi
		return 1
	fi

	if [[ "$had_local_changes" == true ]]; then
		if ! git stash pop; then
			printf 'Repository updated, but local changes could not be reapplied.\n' >&2
			printf 'Resolve the stash conflict manually before running setup again.\n' >&2
			return 1
		fi
	fi
}

if [[ -n "$forced_action" ]]; then
	action="$forced_action"
elif [[ $minimal -eq 1 ]]; then
	# A minimal install has nothing to remove but recorded packages; the
	# uninstall direction has to be asked for explicitly.
	action=install
else
	read -r -p "=> Install or remove this dotfiles setup? [I/r] " action_answer < /dev/tty
	if [[ "$action_answer" =~ ^[Rr]$ ]]; then
		action=remove
	else
		action=install
	fi
fi

# MSYS2 runs on Windows: there is no desktop session to configure, no systemd
# and no login shell to change, so both questions only have one answer there.
if [[ $msys2 -eq 1 ]]; then
	headless=true
	server=false
	printf 'Detected MSYS2: installing the headless configuration.\n'
elif [[ $minimal -eq 1 ]]; then
	# A minimal install is CLI-only by definition: no desktop packages, and the
	# server question only picks a package list this mode ignores.
	headless=true
	server=false
elif [[ $wsl -eq 1 ]]; then
	# Detected, not asked about: WSL has no desktop session to configure - the
	# client decides that with its .wslconfig - and the server question only
	# picks a package list, which is the same list here.
	headless=true
	server=false
	printf 'Detected WSL (%s): installing the headless configuration.\n' "${WSL_DISTRO_NAME:-unknown distro}"
else
	read -r -p "=> Is this a headless installation? [Y/n] " headless_answer < /dev/tty
	if [[ "$headless_answer" =~ ^[Nn]$ ]]; then
		headless=false
	else
		headless=true
	fi

	# Server installs are headless-only: only CLI software, then exit early
	if [[ "$headless" == true ]]; then
		read -r -p "=> Is this a server installation? [Y/n] " server_answer < /dev/tty
		if [[ "$server_answer" =~ ^[Nn]$ ]]; then
			server=false
		else
			server=true
		fi
	else
		server=false
	fi
fi

# Reads the MSYS2 package names the way the Windows setup reads its winget list:
# one exact name per line, blank lines and lines starting with '#' ignored, and
# carriage returns dropped because a Windows checkout may keep them.
read_msys2_packages() {
	if [[ ! -f "$msys2_pkg_file" ]]; then
		printf 'Error: package list not found: %s\n' "$msys2_pkg_file" >&2
		return 1
	fi
	sed -e 's/\r$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$msys2_pkg_file" |
		grep -v -e '^#' -e '^$'
}

# Install packages based on distro
install_packages() {
	if [[ $minimal -eq 1 ]]; then
		# The short minimal list, installed before the repository exists.
		if command -v apt-get >/dev/null 2>&1; then
			run_as_root apt-get update
			run_as_root apt-get install -y $apt_minimal_pkg_list
		elif command -v dnf >/dev/null 2>&1; then
			run_as_root dnf install -y $dnf_minimal_pkg_list
		elif command -v pacman >/dev/null 2>&1; then
			# --needed: a plain -S would reinstall every run, and -u is left out
			# because an installer must not upgrade the whole system (on MSYS2
			# that replaces runtime DLLs under running shells).
			run_as_root pacman -Sy --noconfirm --needed $pacman_minimal_pkg_list
		else
			printf 'Error: supported package manager not found (apt-get, dnf, or pacman).\n' >&2
			return 1
		fi
		return 0
	fi

	if [[ $msys2 -eq 1 ]]; then
		local msys2_packages
		# --needed: skip what is installed (a plain -S reinstalls every run);
		# no -Syu: upgrading the whole MSYS2 tree replaces runtime DLLs under
		# the shells that are currently running and breaks them.
		msys2_packages=$(read_msys2_packages)
		run_as_root pacman -Sy --noconfirm --needed $msys2_packages
	elif command -v apt &> /dev/null; then
		run_as_root apt update
		if [[ "$server" == true ]]; then
			run_as_root apt install -y $apt_common_pkg_list
		elif [[ "$headless" == false ]]; then
			run_as_root apt install -y $apt_common_pkg_list $apt_graphical_pkg_list
		else
			run_as_root apt install -y $apt_common_pkg_list
		fi
    elif command -v pacman &> /dev/null; then
		if [[ "$server" == true ]]; then
			run_as_root pacman -Syu --noconfirm $pacman_common_pkg_list
		elif [[ "$headless" == false ]]; then
			run_as_root pacman -S --noconfirm $pacman_common_pkg_list $pacman_graphical_pkg_list
		else
			run_as_root pacman -S --noconfirm $pacman_common_pkg_list
		fi
    elif command -v dnf &> /dev/null; then
		# lf is not in the Fedora repositories; it comes from lsevcik's COPR
		run_as_root dnf -qy copr enable lsevcik/lf ||
			printf 'Could not enable the lf COPR; lf will be skipped.\n' >&2
		if [[ "$server" == true ]]; then
			run_as_root dnf install --skip-unavailable -y $dnf_common_pkg_list
		elif [[ "$headless" == false ]]; then
			run_as_root dnf install --skip-unavailable -y $dnf_common_pkg_list $dnf_graphical_pkg_list
		else
			run_as_root dnf install --skip-unavailable -y $dnf_common_pkg_list
		fi
        if [[ "$headless" == false ]]; then
		    # enable repos
				   run_as_root dnf -qy copr enable lihaohong/yazi
		    run_as_root rpm --import https://packages.microsoft.com/keys/microsoft.asc &&
		    run_as_root dnf -qy install \
			    "https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
			    "https://download1.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm"
		    run_as_root dnf -qy install --nogpgcheck --repofrompath 'terra,https://repos.fyralabs.com/terra$releasever' terra-release
		    echo -e "[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\nautorefresh=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=https://packages.microsoft.com/keys/microsoft.asc" | run_as_root tee /etc/yum.repos.d/vscode.repo > /dev/null
		    # install packages
		    run_as_root dnf -qy install espanso-wayland yazi
		    # run_as_root dnf -qy install onedrive
		    run_as_root dnf -qy install code
		    # curl -fsS https://dl.brave.com/install.sh | sh
		    # enable espanso
		    run_as_root setcap "cap_dac_override+p" "$(command -v espanso)"
		    espanso service register
        fi
    fi
}

set_default_shells() {
	if [[ $msys2 -eq 1 ]]; then
		# MSYS2 starts its shells from Windows Terminal, not from the shell
		# recorded in /etc/passwd, and it has no chsh to change it anyway.
		printf 'Note: MSYS2 has no chsh; start fish from its own terminal profile.\n'
		return 0
	fi

	local fish_path
	fish_path=$(command -v fish)

	run_as_root chsh -s "$fish_path" "$current_user" || true
	run_as_root chsh -s "$fish_path" root || true
}

# --- minimal mode -----------------------------------------------------------
# --minimal is the former linux/minimal.sh. It runs before the repository
# exists, so it fetches the configuration files and the fish snippets from
# raw.githubusercontent.com exactly as that script did.

minimal_fish_config_url="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fish/config.fish"
minimal_fastfetch_config_url="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fastfetch/config.jsonc"
minimal_confd_url_prefix="https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.config/fish/conf.d"
minimal_confd_api_url="https://api.github.com/repos/almostlight/dotfiles/contents/common/home/.config/fish/conf.d?ref=main"

install_minimal_fastfetch() {
	# fastfetch is optional and missing from some distro releases, so install it
	# best-effort: an unavailable package must not abort the minimal setup.
	if command -v apt-get >/dev/null 2>&1; then
		run_as_root apt-get install -y fastfetch 2>/dev/null ||
			printf 'Warning: fastfetch is not available via apt-get; skipping it.\n' >&2
	elif command -v dnf >/dev/null 2>&1; then
		run_as_root dnf install -y fastfetch 2>/dev/null ||
			printf 'Warning: fastfetch is not available via dnf; skipping it.\n' >&2
	else
		# fastfetch lives in the ucrt64 repository on MSYS2, not in msys.
		local fastfetch_pkg=fastfetch
		if [[ $msys2 -eq 1 ]]; then
			fastfetch_pkg=mingw-w64-ucrt-x86_64-fastfetch
		fi
		run_as_root pacman -S --noconfirm --needed "$fastfetch_pkg" 2>/dev/null ||
			printf 'Warning: fastfetch is not available via pacman; skipping it.\n' >&2
	fi
}

configure_ssh_server() {
	local ssh_service=sshd
	if command -v apt-get >/dev/null 2>&1; then
		ssh_service=ssh
	fi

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
		return 1
	fi
}

# Unlike set_default_shells, this registers fish in /etc/shells first and only
# runs chsh when the recorded shell actually differs.
set_fish_login_shell() {
	if [[ $msys2 -eq 1 ]]; then
		# MSYS2 starts its shells from the terminal profile, not from the shell
		# recorded in /etc/passwd, and ships no chsh to change that record anyway.
		printf 'Note: MSYS2 has no login shell to change; start fish from its own terminal profile.\n'
		return 0
	fi

	local fish_path current_shell
	fish_path=$(command -v fish)
	if [[ -z "$fish_path" ]]; then
		# Setting a login shell that is not installed would lock the user out.
		printf 'Warning: fish is not on PATH; leaving the login shell unchanged.\n' >&2
		return 0
	fi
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
}

download_minimal_configs() {
	local config_dir="$HOME/.config/fish"
	local config_path="$config_dir/config.fish"
	local confd_dir="$config_dir/conf.d"
	local fastfetch_config_path="$HOME/.config/fastfetch/config.jsonc"
	local confd_name confd_json
	local -a confd_names

	# The EXIT trap reads these after this function has returned, so they are
	# script globals rather than locals.
	config_tmp=
	fastfetch_config_tmp=
	confd_tmp=
	mkdir -p "$config_dir"
	config_tmp=$(mktemp)
	trap 'rm -f "$config_tmp" "$fastfetch_config_tmp" "$confd_tmp"' EXIT
	wget --no-verbose --output-document="$config_tmp" "$minimal_fish_config_url"
	if [[ ! -e "$config_path" ]] || ! cmp -s "$config_tmp" "$config_path"; then
		mv "$config_tmp" "$config_path"
	fi

	# Deploy every fish snippet from conf.d, skipping editor backups (*~, *.swp,
	# dotfiles).
	mkdir -p "$confd_dir"
	if confd_json=$(wget -qO- "$minimal_confd_api_url"); then
		mapfile -t confd_names < <(printf '%s\n' "$confd_json" |
			sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' | grep -E '\.fish$' |
			grep -vE '~$|\.swp$|^\.')
		for confd_name in "${confd_names[@]}"; do
			confd_tmp=$(mktemp)
			wget --no-verbose --output-document="$confd_tmp" "$minimal_confd_url_prefix/$confd_name"
			if [[ ! -e "$confd_dir/$confd_name" ]] || ! cmp -s "$confd_tmp" "$confd_dir/$confd_name"; then
				mv "$confd_tmp" "$confd_dir/$confd_name"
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
	wget --no-verbose --output-document="$fastfetch_config_tmp" "$minimal_fastfetch_config_url"
	if [[ ! -e "$fastfetch_config_path" ]] || ! cmp -s "$fastfetch_config_tmp" "$fastfetch_config_path"; then
		mv "$fastfetch_config_tmp" "$fastfetch_config_path"
	fi
}

prepare_ssh_key() {
	local key_path="$HOME/.ssh/id_ed25519"
	local keygen_rc ssh_status

	mkdir -p "$HOME/.ssh"
	chmod 700 "$HOME/.ssh"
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

	if [[ ! -f "$key_path.pub" ]]; then
		printf 'Warning: no SSH public key available; skipping the GitHub SSH test.\n' >&2
		return 0
	fi

	printf '\nYour SSH public key (copy it to GitHub):\n'
	cat "$key_path.pub"
	printf '\nYour GitHub SSH label:\n'
	printf '%s@%s\n' "$(whoami)" "$(hostname)"
	printf '\nAdd both values at https://github.com/settings/ssh/new.\n'

	printf '\nTesting GitHub SSH access:\n'
	ssh_status=0
	ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new git@github.com || ssh_status=$?
	# 0 and 1 both mean GitHub answered; anything else is a real failure.
	if [[ $ssh_status -ne 0 && $ssh_status -ne 1 ]]; then
		printf 'GitHub SSH test failed with status %d.\n' "$ssh_status" >&2
		return "$ssh_status"
	fi
}

run_minimal_install() {
	record_new_packages
	install_packages
	install_minimal_fastfetch
	configure_ssh_server
	set_fish_login_shell
	download_minimal_configs
	prepare_ssh_key
}

run_minimal_uninstall() {
	printf 'Note: the downloaded fish and fastfetch configuration stays in place.\n'
	restore_login_shells
	remove_packages
}

selected_package_list() {
	local common_packages graphical_packages
	if [[ $minimal -eq 1 ]]; then
		if command -v apt >/dev/null 2>&1; then
			printf '%s\n' "$apt_minimal_pkg_list"
		elif command -v pacman >/dev/null 2>&1; then
			printf '%s\n' "$pacman_minimal_pkg_list"
		else
			printf '%s\n' "$dnf_minimal_pkg_list"
		fi
		return 0
	fi
	if [[ $msys2 -eq 1 ]]; then
		# MSYS2 is headless by definition here, so the graphical list is skipped
		read_msys2_packages
		return 0
	fi
	if command -v apt &> /dev/null; then
		common_packages="$apt_common_pkg_list"
		graphical_packages="$apt_graphical_pkg_list"
	elif command -v pacman &> /dev/null; then
		common_packages="$pacman_common_pkg_list"
		graphical_packages="$pacman_graphical_pkg_list"
	else
		common_packages="$dnf_common_pkg_list"
		graphical_packages="$dnf_graphical_pkg_list"
	fi
	if [[ "$headless" == false ]]; then
		printf '%s %s\n' "$common_packages" "$graphical_packages"
	else
		printf '%s\n' "$common_packages"
	fi
}

package_is_installed() {
	local package="$1"
	if command -v apt &> /dev/null; then
		dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'install ok installed'
	elif command -v pacman &> /dev/null; then
		# -T also accepts a package that is installed under another name and
		# provides this one (bsdunzip provides unzip on MSYS2).
		pacman -T "$package" &> /dev/null
	elif command -v dnf &> /dev/null; then
		rpm -q "$package" &> /dev/null
	else
		return 1
	fi
}

record_new_packages() {
	if [[ -e "$package_state_file" ]]; then
		return 0
	fi

	mkdir -p "$state_dir"
	: > "$package_state_file"
	local package
	for package in $(selected_package_list); do
		if ! package_is_installed "$package"; then
			printf '%s\n' "$package" >> "$package_state_file"
		fi
	done
}

record_login_shells() {
	if [[ -e "$shell_state_file" || $msys2 -eq 1 ]]; then
		return 0
	fi

	local user_shell root_shell
	user_shell=$(getent passwd "$current_user" | cut -d: -f7)
	root_shell=$(getent passwd root | cut -d: -f7)
	mkdir -p "$state_dir"
printf '%s:%s\n' "$current_user" "$user_shell" > "$shell_state_file"
printf 'root:%s\n' "$root_shell" >> "$shell_state_file"
}

restore_login_shells() {
	if [[ ! -f "$shell_state_file" ]]; then
		return 0
	fi

	local account shell
	while IFS=: read -r account shell; do
		[[ -n "$account" && -n "$shell" ]] || continue
		run_as_root chsh -s "$shell" "$account" || true
	done < "$shell_state_file"
	rm -f "$shell_state_file"
}

remove_packages() {
	if [[ ! -s "$package_state_file" ]]; then
		printf 'No package manifest found; leaving installed packages untouched.\n'
		return 0
	fi

	local packages=()
	mapfile -t packages < "$package_state_file"
	if command -v apt &> /dev/null; then
		run_as_root apt remove -y "${packages[@]}"
	elif command -v pacman &> /dev/null; then
		run_as_root pacman -Rns --noconfirm "${packages[@]}"
	elif command -v dnf &> /dev/null; then
		run_as_root dnf remove -y "${packages[@]}"
	fi
	rm -f "$package_state_file"
}

if [[ $minimal -eq 1 ]]; then
	# Minimal mode stops here: no cache wipe, no clone, no deploy.sh.
	if [[ "$action" == remove ]]; then
		printf '\n==> Minimal uninstall: recorded packages and login shells\n'
		run_minimal_uninstall
	else
		printf '\n==> Minimal install: CLI packages, SSH server, fish, configuration\n'
		run_minimal_install
	fi
	exit 0
fi

if [[ -d "$HOME/.cache" ]]; then
	find "$HOME/.cache" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi
if [[ "$action" == install && $msys2 -eq 1 ]]; then
	# The package list ships in the repository, so it cannot be read yet. git is
	# the one package the clone itself needs, and it is already there on most
	# MSYS2 installs; the rest are installed below, from the clone.
	if ! command -v git &> /dev/null; then
		run_as_root pacman -Sy --noconfirm --needed git
	fi
elif [[ "$action" == install ]]; then
	record_new_packages
	install_packages
	record_login_shells
	set_default_shells
fi

if [[ "$server" == true ]]; then
	echo "Server install: deploying CLI software only..."
fi

echo

mkdir -p "$git_dir"
echo "$target_path"
if [[ -d "$target_path/.git" ]]; then 
	echo "Dotfiles repository target path exists! Pulling repository..."
	cd "$target_path" && update_repository
else
	if [[ -e "$target_path" ]]; then
		printf 'Error: target path exists but is not a Git repository: %s\n' "$target_path" >&2
		exit 1
	fi
	echo "Cloning dotfiles repository..."
	if ! git clone "$repo_ssh_url" "$target_path" --depth 1; then
		printf 'SSH clone failed; retrying over HTTPS.\n' >&2
		rm -rf "$target_path"
		git clone "$repo_https_url" "$target_path" --depth 1
	fi
fi

cd "$target_path"
if [[ "$headless" == false ]]; then
	if ! git submodule update --init --recursive --depth 1; then
		printf 'SSH submodule clone failed; retrying over HTTPS.\n' >&2
		git -c submodule.themes.url="$themes_https_url" submodule update --init --recursive --depth 1
	fi
fi

if [[ "$action" == install && $msys2 -eq 1 ]]; then
	# The clone now provides windows/msys-packages.txt, so install the rest.
	record_new_packages
	install_packages
fi

export DOTFILES_HEADLESS="$headless"
if [[ "$action" == remove ]]; then
	"$target_path/linux/scripts/deploy.sh" --uninstall
	restore_login_shells
	remove_packages
else
	exec "$target_path/linux/scripts/deploy.sh"
fi
