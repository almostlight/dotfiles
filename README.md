## Overview

This repository stores configuration files and scripts used to set up and manage a Linux desktop environment.

## Structure

- `home/headless/`: the base terminal, fish shell, Vim, and other CLI configuration.
- `home/graphical/`: desktop and graphical application configuration layered on top of `home/headless/`.
- `themes/`: desktop themes and icons.
- `scripts/`: helper scripts to deploy and install the configuration.

## Deployment

#### 1. Automatic
Run: 
```bash
curl -sSL https://raw.githubusercontent.com/almostlight/dotfiles/main/scripts/post-install/full.sh | bash
```
It will install necessary packages, clone the repository, and deploy the config.
The repository is cloned over SSH (`git@github.com:almostlight/dotfiles.git`) at
depth 1, falling back to HTTPS when no GitHub SSH key is available.
The script asks whether the system is WSL/headless so graphical packages and
desktop services can be skipped. Headless mode deploys only the base
configuration; graphical mode deploys that same base plus the graphical
configuration, including the icon pack. The icon pack is not downloaded for
headless installs. Vim and fish are installed by default, with fish configured
as the login shell for both the current user and root.
Choosing `r` at the first prompt removes the packages installed by the script
and restores the most recent configuration backup.

For a minimal headless setup, run:
```bash
curl -sSL https://raw.githubusercontent.com/almostlight/dotfiles/main/scripts/post-install/minimal.sh | bash
```
This installs Git, an SSH server, fish, and wget; configures fish for the
current user; downloads the fish and fastfetch configurations; and prepares a
GitHub SSH key.
#### 2. Manual
Review the files under `home/` and `rc/` and adapt as you see fit. Run `./scripts/deploy.sh` to symlink configuration files into your home directory.
The deploy script moves the `themes` submodule to the newest commit of its
remote before linking theme assets, so the commit pinned here does not decide
which themes get deployed.

## Contributing

Feel free to open issues or submit improvements! 

## Notes

- The deploy script creates a backup of your configuration, but if you're worried about your files you should manually back up the existing configuration before running any of these scripts.
- This repository is tailored to the original author's environment; adapt as needed for your system.
- You might need to log out or reboot for all changes to be applied.
