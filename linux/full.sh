#!/bin/bash
set -Eeuo pipefail

apt_common_pkg_list="git curl jq tailscale vim lf unzip openssh-server build-essential fastfetch trash-cli tesseract-ocr wget fish"
apt_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fonts-firacode"
pacman_common_pkg_list="git curl jq tailscale vim lf unzip openssh base-devel fastfetch trash-cli tesseract wget fish"
pacman_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fira-code-fonts"
dnf_common_pkg_list="git curl jq tailscale vim lf unzip openssh base-devel fastfetch trash-cli tesseract wget fish"
dnf_graphical_pkg_list="firefox sway waybar wmenu wl-clipboard alacritty fira-code-fonts"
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

read -r -p "=> Install or remove this dotfiles setup? [I/r] " action_answer < /dev/tty
if [[ "$action_answer" =~ ^[Rr]$ ]]; then
	action=remove
else
	action=install
fi

# MSYS2 runs on Windows: there is no desktop session to configure, no systemd
# and no login shell to change, so both questions only have one answer there.
if [[ $msys2 -eq 1 ]]; then
	headless=true
	server=false
	printf 'Detected MSYS2: installing the headless configuration.\n'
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

selected_package_list() {
	local common_packages graphical_packages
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
