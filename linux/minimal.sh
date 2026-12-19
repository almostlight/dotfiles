#!/usr/bin/env bash
# Minimal install: CLI packages, an SSH server, fish, the fish/fastfetch
# configuration, and an SSH key. Kept as its own entry point because the README
# documents it, but the logic lives in full.sh --minimal so there is one
# installer to maintain. Arguments are passed straight through.
set -Eeuo pipefail

readonly full_sh_url="https://raw.githubusercontent.com/almostlight/dotfiles/main/linux/full.sh"

# In a checkout, run the sibling script: no download, works offline.
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
	script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
	if [[ -f "$script_dir/full.sh" ]]; then
		exec bash "$script_dir/full.sh" --minimal "$@"
	fi
fi

# curl ... | bash: there is no local file, so fetch the current one.
script=$(mktemp)
trap 'rm -f "$script"' EXIT
curl -fsSL "$full_sh_url" --output "$script"
bash "$script" --minimal "$@"
