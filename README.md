## Structure

| Path | Contents |
| --- | --- |
| `common/home/` | Home configuration shared by both systems: `.config/` (fish, fastfetch, lightvim, lf), `.vimrc`, `.ideavimrc`, and `.vim/` |
| `common/themes/` | Desktop themes and icons (Git submodule) |
| `linux/home/.config/graphical/` | Linux-only graphical configuration, layered on top of `common/home/.config/` |
| `linux/full.sh` | Linux installer: packages, clone, deploy. Also carries the minimal flow behind `--minimal` |
| `linux/minimal.sh` | Minimal headless entry point: a short wrapper that runs `linux/full.sh --minimal` |
| `linux/scripts/` | `deploy.sh`, plus `spotifyd.sh`, `wallpaper.sh`, `zsh.sh`, and `pol.traineddata` |
| `windows/setup.ps1` | Windows provisioning flow: self-elevates, runs numbered phases, verifies the result |
| `windows/SetupFunctions.ps1` | Shared helpers (logging, downloads, registry, symbolic links, DISM feature state). Dot-sourced by `setup.ps1` and `msys2_setup.ps1` |
| `windows/msys2_setup.ps1` | The MSYS2 development environment. Also runnable on its own |
| `windows/winget-packages.txt` | Package IDs installed by `setup.ps1`. One exact winget ID per line; a line starting with `#` is disabled |
| `windows/msys-packages.txt` | MSYS2 packages installed by `msys2_setup.ps1` and `linux/full.sh`. One exact package name per line; a line starting with `#` is disabled |
| `windows/home/` | Windows-specific configuration deployed to `%USERPROFILE%`: `komorebi.json`, `komorebi.bar.json`, `.config/whkdrc`, `workspace-apps.json` |
| `windows/scripts/` | Helper scripts deployed to `%USERPROFILE%\scripts`: `windows-startup.ps1`, `open-workspace-apps.ps1`, `keep_taskbar_hidden.ps1`, `komorebi-toggle-manage.ps1`, and `autohotkey/`. `StartupLauncher.cs` stays in the repository and is compiled into `windows-startup-launcher.exe` by `setup.ps1` |
| `tests/` | `run.sh` and the checks it drives: shell syntax, PowerShell parse, the shared PowerShell helpers, `deploy.sh` linking in a sandboxed `HOME`, the `full.sh` options and its `--minimal` flow against stub commands, and the phase/step sequence of `setup.ps1 -WhatIf` against `tests/expected-steps.txt`. `.github/workflows/verify.yml` runs it on Linux and Windows |

## Shared configuration

Both deployers read `common/home` first and let the platform tree win on name
clashes. On Linux, `deploy.sh` links every entry of `common/home/.config` into
`~/.config` and `.vimrc`, `.ideavimrc`, `.vim` into `$HOME`, then layers
`linux/home/.config/graphical` on top. On Windows, `setup.ps1` links the same
shared files into `%USERPROFILE%`, then deploys `windows\home` and
`windows\scripts` over them.

## Linux

### 1. Automatic

```bash
curl -sSL https://raw.githubusercontent.com/almostlight/dotfiles/main/linux/full.sh | bash
```

It also takes flags for the cases where the prompts are in the way:

| Flag | Effect |
| --- | --- |
| `--minimal` | CLI-only install; nothing is cloned and `deploy.sh` does not run |
| `--install` / `--uninstall` | Skip the install/remove prompt |
| `--help` | Print the usage |

Pass them through bash: `curl -sSL .../linux/full.sh | bash -s -- --uninstall`.

It installs the necessary packages, clones the repository, and deploys the
configuration. The repository is cloned over SSH
(`git@github.com:almostlight/dotfiles.git`) at depth 1, falling back to HTTPS
when no GitHub SSH key is available.

WSL and MSYS2 are detected rather than asked about. WSL reports itself through
`WSL_DISTRO_NAME`/`WSL_INTEROP` and, failing that, through a kernel release
string containing `microsoft`; both are treated as headless, which deploys only
the base configuration. Everywhere else the script asks whether the system is
headless, because a desktop-less native install cannot be detected reliably.
Graphical mode deploys that same base plus the graphical configuration,
including the icon pack, which is not downloaded for headless installs. Vim and
fish are installed by default, with fish configured as the login shell for both
the current user and root. Choosing `r` at the first prompt removes the packages
installed by the script and restores the most recent configuration backup.

On WSL the service steps are skipped when `systemd` is not running, which is the
default unless the client enables it in `.wslconfig`. `deploy.sh` makes the same
two decisions when run on its own, so a direct run on WSL behaves the same.

### 2. Minimal headless

```bash
curl -sSL https://raw.githubusercontent.com/almostlight/dotfiles/main/linux/minimal.sh | bash
```

This installs Git, an SSH server, fish, and wget; configures fish for the current
user; downloads the fish and fastfetch configurations; and prepares a GitHub SSH
key.

`minimal.sh` is only a wrapper: it downloads `linux/full.sh` and runs it with
`--minimal`, so there is one installer to maintain. The same flow is available
directly:

```bash
curl -sSL https://raw.githubusercontent.com/almostlight/dotfiles/main/linux/full.sh | bash -s -- --minimal
```

A minimal install records the packages it installs, so `--minimal --uninstall`
removes them again. The downloaded configuration files stay in place.

### 3. Manual

Review the files under `common/home/` and `linux/home/.config/graphical/` and
adapt as you see fit, then run `./linux/scripts/deploy.sh` to symlink the
configuration into your home directory.

`deploy.sh` moves anything it replaces to `~/.backup/<date>_<time>/` before
linking — one directory per run, so repeated runs keep every earlier copy —
moves the `common/themes` submodule to the newest commit of its remote before
linking theme assets (so the commit pinned here does not decide which themes get
deployed), installs spotifyd and the tesseract data, and enables the desktop
services. `./linux/scripts/deploy.sh --uninstall` removes the links and restores
the most recent backup.

### 4. MSYS2

Both installers work inside MSYS2 and detect it from `uname -s` (`MSYS*`,
`MINGW*` or `CYGWIN*`):

- `pacman` runs as the invoking user, because MSYS2 ships no working `sudo`, and
  with `--needed`. Neither script upgrades the whole tree (`-Syu`): that replaces
  runtime DLLs under the shells that are already running.
- `full.sh` installs `windows/msys-packages.txt` — the same list
  `msys2_setup.ps1` installs — and skips the graphical set. Because the list
  ships in the repository, it installs `git`, clones (or pulls) first, and then
  installs the rest from the clone. `trash-cli` and `tailscale` stay disabled in
  that file: MSYS2 packages neither of them.
- `full.sh` does not ask the headless/server questions on MSYS2 in either mode,
  and neither mode changes the login shell: MSYS2 starts its shells from the
  terminal profile, so start `fish` from its own profile.
- `--minimal` generates host keys and starts `sshd` directly, since MSYS2 has no
  service manager.
- `deploy.sh` links `common/home` into the MSYS2 home (`C:\msys64\home\<user>`)
  and skips the graphical overlay, the themes, `systemctl`, Tailscale and the
  tesseract data install. Symlinks need developer mode or
  `MSYS=winsymlinks:nativestrict`; otherwise `ln` copies instead of linking.

## Windows

Create a system restore point before running anything:

```powershell
Checkpoint-Computer -Description "Before Windows setup" -RestorePointType "MODIFY_SETTINGS"
```

### 1. Manual

Git and administrator rights are required: the setup self-elevates through UAC
and clones this repository into `%USERPROFILE%\.config\dotfiles_by_almostlight`
for the home configuration and the `themes` submodule. Both clones use SSH
(depth 1) and fall back to HTTPS when no GitHub SSH key is available, so keys are
optional.

```powershell
git clone git@github.com:almostlight/dotfiles.git --depth 1
cd dotfiles\windows
.\setup.ps1
```

Review the scripts first; `.\setup.ps1 -WhatIf` reports what a run would do
without changing anything.

### 2. One-line

```powershell
irm https://raw.githubusercontent.com/almostlight/dotfiles/main/windows/setup.ps1 | iex
```

A piped script is only a string, with no file to relaunch, so it first downloads
itself into `%TEMP%` and re-runs that copy. The copy then stages
`SetupFunctions.ps1`, `msys2_setup.ps1`, `winget-packages.txt`, and
`msys-packages.txt` from the raw base URL defined at the top of `setup.ps1`, and
relaunches elevated. Running from
a file is what lets the packages, debloat, and system-features steps run in
parallel in their own PowerShell windows. The manual path uses the local copies
instead, which is what an edited checkout expects.

### Prompts

The run asks two questions, each with a five-second countdown that defaults to
`n`, and both default to `n` when input is redirected:

- `Install all recommended packages? [y/N]` — `y` installs every enabled ID in
  `winget-packages.txt` and upgrades the installed packages; `n` installs only
  the strictly necessary set (komorebi, whkd, AutoHotkey, PowerToys, PowerShell
  7, MSYS2) and leaves installed packages at their current versions.
- `Install the latest Fedora on WSL? [y/N]`

### Phases

Phases run in order:

1. **Package manager** — installs winget (App Installer) when missing.
2. **Packages, debloat, and system features** — started as separate elevated
   PowerShell windows that run `setup.ps1 -RunStep`, each writing its own log.
   The main flow continues while they work.
3. **Development environment and dotfiles** — `msys2_setup.ps1` in its own
   PowerShell window (`setup.ps1 -RunStep msys2`), waited for before the flow
   continues, then `.vimrc`.
4. **Home configuration and startup** — home config, themes, wallpapers, logon
   tasks.
5. **PowerToys configuration**
6. **System and desktop settings**
7. **Fonts, virtualization, and optional features** — inline when the background
   window could not be started.
8. **Debloat** — inline when the background window could not be started.
9. **Startup** — runs the deployed startup script and restarts Explorer.
10. **Verification**

### Packages

- The installed state is read once from `winget list --source winget` in the
  user context, because the elevated context does not see user-installed
  packages. The table is parsed by the column offsets of its own header, so IDs
  come from the `Id` column rather than from the first word of the name.
- Listed IDs that are missing are installed with `winget install -e`; listed IDs
  that are already present are skipped.
- On a full installation, every installed package whose `Available` column holds
  a newer version is upgraded with `winget upgrade -e`, including packages that
  are not in `winget-packages.txt`. The minimal set only installs what is
  missing and upgrades nothing.
- Retries run on the transient winget exit codes. Failures are logged as
  warnings and do not abort the run.
- Spotify, and portable or user-scope packages, are installed and upgraded with
  the limited user token. A child process inherits elevation, so winget runs
  from a temporary `-RunLevel Limited` scheduled task that is removed
  afterwards. This also catches the case where winget refuses an elevated
  install with exit code `-1978335107` (portable packages such as
  `Benbuck.RBTray`).

### Fonts and terminal

- FiraCode Nerd Font and Bai Jamjuree are installed system-wide and registered
  under `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`.
- `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\FontSubstitutes` maps
  `Segoe UI` to `FiraCode Nerd Font`.
- Windows Terminal `profiles.defaults.font.face` is set to
  `FiraCode Nerd Font Mono` in every settings file found.
- A sign-out or restart is needed before the UI font changes.

### MSYS2 development environment

`msys2_setup.ps1` runs under `pwsh`, falling back to `powershell.exe` when
PowerShell 7 is not installed yet, and configures `C:\msys64`:

- Removes stale `pacman` lock files, then installs and verifies the
  `mingw-w64-ucrt-x86_64-toolchain` (gcc, g++, gdb, make).
- Installs the packages listed in `msys-packages.txt`, resolved next to the
  script so both the clone and the staged `%TEMP%` copy work. The list goes into
  one `pacman -S --needed` transaction, with a package-by-package retry when that
  transaction fails, so a single unknown name cannot block the rest.
- Normalizes the user `PATH` and prepends `ucrt64\bin`, `mingw64\bin`, and
  `usr\bin` when they are missing as whole entries. Blank entries, POSIX paths,
  paths that lost their separator (a second colon), duplicates, and entries the
  machine `PATH` already provides are dropped, and the value is only rewritten
  when it changes, so repeated runs are a no-op.
- Writes `etc\profile.d\zz-windows-path.sh` for sh-like shells and
  `etc\fish\conf.d\zz-windows-path.fish` for fish (fish never sources
  `profile.d`) so MSYS2 shells also see the Windows `PATH`, which makes Windows
  `.exe` files runnable while MSYS2 binaries keep precedence.
- Links `%USERPROFILE%\.vimrc` into the MSYS2 home directory, falling back to a
  copy when symlinks are unavailable.
- Logs to `%USERPROFILE%\scripts\msys2_setup.log`. When it runs from
  `setup.ps1` it runs in the step's own window, so the same output is visible
  there, and the last 20 lines of that log are echoed into the setup log when
  the step fails.

### Home configuration and startup

- This repository is cloned with Git over SSH (depth 1) to
  `%USERPROFILE%\.config\dotfiles_by_almostlight` when it is missing, and
  provides both the home configuration and the theme submodule. The clone falls
  back to HTTPS when the SSH attempt fails.
- `komorebi.json`, `komorebi.bar.json`, `.wslconfig`, `.config\whkdrc`, and
  `workspace-apps.json` are symlinked from `windows\home` in that clone into
  `%USERPROFILE%`; the AutoHotkey scripts, `windows-startup.ps1`,
  `open-workspace-apps.ps1`, `komorebi-toggle-manage.ps1`, and
  `keep_taskbar_hidden.ps1` come from `windows\scripts`. A second bar config for
  a second monitor is picked up from `komorebi.bar.1.json` when that file
  exists. Missing sources are logged as warnings and skipped.
  `.wslconfig` is read by WSL at startup, so a changed value needs
  `wsl --shutdown` before it takes effect.
- The cross-platform layer in `common\home` is deployed first: every entry in
  `common\home\.config` is symlinked into `%USERPROFILE%\.config`, and
  `.vimrc`, `.ideavimrc`, and `.vim` are symlinked into `%USERPROFILE%`.
  Windows-specific files above therefore take precedence on name clashes.
  `.config\lf` is linked to `%APPDATA%\lf` as well, because the MSYS2 `lf` build
  reads its config from the Windows user config directory, not from `.config`.
- `scripts\windows-startup.ps1` is copied instead of linked: the copy staged by
  the elevated relaunch takes precedence over the repository copy, so local
  edits win.
- Anything a link replaces is moved to `%USERPROFILE%\.backup\<timestamp>\`
  first, mirroring `deploy.sh`, so no existing file or directory is deleted. An
  existing link is replaced in place, and a link that already points at the
  repository is left alone, so repeated runs are cheap. When the link cannot be
  created, the original is moved back and the step logs a warning.
- `.vimrc` is symlinked to `%APPDATA%\Code\User\.vimrc`, and is
  downloaded from the dotfiles repository when it does not exist yet.
- The home folder and `%USERPROFILE%\.config` are pinned to Quick Access, and
  shortcuts to the local and global Startup folders are created in
  `%USERPROFILE%\.config`.
- The legacy `01-startup.lnk` shortcut is removed from the global Startup folder.
- Two logon tasks are registered:
  - `Graphical Environment Startup` runs `scripts\windows-startup-launcher.exe`
    at logon, highest privileges, task priority 0, no execution time limit. When
    the launcher is missing it runs `windows-startup.ps1` instead.
  - `Komorebi Process Watchdog` runs the same script with `-BarWatchdog`,
    restarted every minute up to 999 times with no execution time limit, and is
    started immediately. It keeps `komorebi` and one `komorebi-bar` per monitor
    running, dropping to a single bar when displays are duplicated so bars do not
    stack, keeps a single `whkd` next to `komorebi`, restarts both through the
    launcher, and guards itself with a named mutex.

### Desktop sessions

Logon runs in two stages, because `powershell.exe` needs seconds to load while
the disk is busy:

1. `scripts\windows-startup-launcher.exe` — `windows\scripts\StartupLauncher.cs`
   compiled by `setup.ps1`, with no dependencies. It creates `komorebi`, `whkd`,
   PowerToys, `komorebi-bar`, and AutoHotkey with `HIGH_PRIORITY_CLASS` at
   creation, so none of them ever runs at normal priority, and with EcoQoS
   power throttling off so the startup burst is not parked on efficiency cores.
   It skips whatever is already running, and writes
   `%TEMP%\windows-startup-launcher.log`. The launcher starts `whkd` itself
   instead of passing `--whkd` to `komorebic`, which keeps `whkd` at high
   priority and starts it in parallel with `komorebi` rather than seconds after
   it.
2. `windows-startup.ps1` — the idempotent remainder, started by the launcher:
   it tops up the priorities of `komorebi`, `whkd`, `komorebi-bar`, PowerToys,
   and AutoHotkey, starts PowerToys and `master.ahk` when they are not running,
   and then launches the workspace applications.

Defender real-time scanning is excluded for the `komorebi`, `whkd`, AutoHotkey,
and PowerToys directories and for `%USERPROFILE%\scripts`, since scanning those
binaries at every logon was the largest remaining cost. The exclusions are
skipped with a warning when Defender is unavailable or Tamper Protection refuses
them.

`scripts/open-workspace-apps.ps1` runs at logon when `workspace-apps.json`
exists: it resolves each workspace name against `komorebi.json`, waits for
`komorebic state` to answer, opens the listed programs, and moves their windows
to the named workspace. Edit `workspace-apps.json` to change the mapping, run the
script with `-WhatIf` to preview, or delete the file to disable auto-launch.

### PowerToys

PowerToys is stopped, configured through `PowerToys.Settings.CLI.exe`, and
restarted:

- Enabled: PowerLauncher, AutoHideCursor, PowerAccent, PowerPreview,
  RegistryPreview.
- Disabled: FancyZones, Workspaces, AltWindowCycle.
- The PowerLauncher hotkey is set to `Alt+Space`.

### System and desktop settings

- **RDP** — `fDenyTSConnections=0` and the Remote Desktop firewall group
  enabled.
- **Dark mode** — `AppsUseLightTheme` and `SystemUsesLightTheme` set to 0 with
  transparency off; the change is broadcast so it applies immediately.
- **Taskbar** — icons left-aligned and small, search box, Task View, and Copilot
  button hidden, End Task enabled.
- **Classic context menu** — restores the Windows 10 style menu on Windows 11.
- **Square corners** — `WindowCornerPreference=1` under
  `HKCU:\Software\Microsoft\Windows\DWM` so windows are not rounded.
- **Snap** — Snap Assist and window arrangement disabled.
- **Accent colour** — `0xFF24AEDF`.
- **Input indicator** — hidden via
  `HKCU:\Control Panel\Input Method\ShowStatus=2`.
- **Taskbar pins** — all pinned items removed and Explorer restarted.
- **Keyboard** — `pl-PL` with the `0415:00000415` Polish (programmer) layout.
- **Debloat** — 18 consumer AppX packages removed for all users (Xbox, Zune,
  Bing News and Weather, Office Hub, Teams, Skype, and related), and OneDrive
  removed from the Explorer navigation pane.
- **Scheduled-task debloat** — seven Application Experience, CEIP, and Feedback
  tasks disabled. They are kept, only their state changes, so they can be
  re-enabled.

### Autostart

Third-party apps are stripped from every autostart surface:

- Matching `Run` and `RunOnce` entries under `HKCU`, `HKLM`, and
  `HKLM\Software\WOW6432Node`.
- Matching items in the per-user and global Startup folders.
- Matching logon-trigger scheduled tasks.
- Matching `StartupApproved` entries are re-written to the disabled state so a
  re-added `Run` entry stays off.
- The new Teams startup task is disabled
  (`AppModel\SystemAppData\...\TeamsTfwStartupTask` `State=0`).
- Discord's own `OPEN_ON_STARTUP` is set to `false`, because it re-adds its `Run`
  entry on launch.

The matching list covers Discord, Teams, Skype, Slack, Zoom, Spotify, Signal,
Notion, Nextcloud, qBittorrent, OpenVPN, Tailscale, HWiNFO, Steam, Epic Games
Launcher, Adobe, and OneDrive.

Selecting the full installation keeps OpenVPN out of that list: a `Run` entry
pointing at `openvpn-gui.exe --connect <first .ovpn profile>` is added and marked
enabled, so the VPN starts and reconnects at logon.

### Virtualization and optional features

- `Microsoft-Hyper-V-All`, `VirtualMachinePlatform`, and
  `Microsoft-Windows-Subsystem-Linux` are enabled by default through
  `dism.exe /norestart`. Features already enabled are skipped, and no reboot is
  forced.
- On a full installation, the `WirelessDisplay` and `XPS-Viewer` optional
  features are enabled. Features missing from the current build are skipped with
  a warning.
- Fedora is installed on WSL when requested and not already present.

## Theme assets

Themes come from the `common/themes` submodule. Both deployers initialise it
when empty and then move it to the newest commit of its remote, so the commit
pinned by this repository is not what gets deployed. Windows matches assets by
file name anywhere under the submodule, so a new theme directory needs no script
change:

| Asset | Deployed to | Behaviour |
| --- | --- | --- |
| `*.vim` | `%USERPROFILE%\vimfiles\colors`, plus `%USERPROFILE%\.vim\colors` when `.vim` is not itself linked to the clone | Symlinked, so editing the theme updates vim (MSYS2) and Windows vim; the shared `.vim` from `common\home` already ships the color schemes, so the repo is never written to |
| a `vscode*` directory with a `package.json` | `%USERPROFILE%\.vscode\extensions\<publisher>.<name>-<version>` | Copied, then `workbench.colorTheme` is set to the manifest's `vs-dark` theme |
| `*terminal*.json` scheme arrays | Windows Terminal `settings.json` | Merged into `schemes`, then `profiles.defaults.colorScheme` is set to the first scheme whose name contains `Dark` |
| `default.png`, `default_lock.png` | `%USERPROFILE%\.config` | Symlinked and applied as desktop and lock screen wallpaper, falling back to `windows\home\.config` |

On Linux, `deploy.sh` links the plasma desktop theme, look-and-feel, colour
schemes, and icon pack into `~/.local/share`, links the two wallpapers into
`~/.config`, copies the VSCode extension into every extensions directory that
exists, and merges the Windows Terminal scheme when running under WSL. Vim
colour schemes on Linux come from `common/home/.vim/colors`, which is linked as
part of the shared `.vim`. The submodule ships `navy-gold/`:
`navy-gold.vim`, `navy-gold-light.vim`, the `vscode-navy-gold` extension
(`almostlight.navy-gold-theme`, theme `Navy Gold Dark`),
`windows-terminal-navy-gold.json`, and the two wallpapers. An empty or missing
submodule logs a warning and leaves the machine unchanged. vim only uses the
scheme once `.vimrc` selects it (`colorscheme navy-gold`).

Theme updates arrive with a new submodule commit. To pull them into an existing
Windows machine:

```powershell
git -C "$env:USERPROFILE\.config\dotfiles_by_almostlight" pull
.\setup.ps1
```

## Logging

Every Windows run writes `%USERPROFILE%\scripts\setup.<timestamp>.log` with
timestamps and `INFO`/`WARN`/`ERROR`/`SUCCESS` levels. Background steps log to
`setup.<timestamp>.<step>.log` beside it. The last line the main log always
carries is `Setup finished: SUCCESS` or `Setup finished: FAILURE (exit code 1)`,
so the outcome survives the window closing.

The log is then opened for you. Because the setup runs elevated and the Windows
11 Notepad is a packaged app, which a high-integrity process cannot activate, an
editor that is not packaged (VS Code, when installed) is tried first while
elevated; otherwise the file is handed to the shell so your own `.log`
association applies. If neither starts, Explorer opens with the file selected.
The path is always printed as well:

```powershell
notepad "$env:USERPROFILE\scripts\setup.<timestamp>.log"
```

## Dry run and verification

```powershell
.\setup.ps1 -WhatIf
```

`-WhatIf` still collects the two preferences and prints the phases and steps, but
makes no changes and writes no log.

A normal Windows run verifies these before finishing, logging `PASS` or `FAIL`
per check:

- The input method indicator is hidden.
- The taskbar search, Task View, and Copilot values are 0.
- Window corners are set to square.
- The Polish keyboard layout is configured.
- `scripts\windows-startup.ps1` is deployed.
- The startup launcher is compiled next to it.
- The `Graphical Environment Startup` and `Komorebi Process Watchdog` tasks are
  registered, and the startup task runs the launcher.
- Hyper-V is enabled.
- The Teams startup task is disabled.
- No third-party autostart entries remain in the `Run` keys or Startup folders.
- The OpenVPN `Run` entry is present on full installations.

A failed check is logged as an error, and the script returns exit code `1`.
Failed steps set the same exit code without aborting the rest of the run.

## What Gets Modified (Windows)

- **Registry** — Explorer and taskbar settings, dark mode, accent colour, context
  menu, input method, StartupApproved, font substitution, lock screen image, RDP.
- **Firewall** — the Remote Desktop rule group.
- **Windows features** — Hyper-V, Virtual Machine Platform, WSL, and on full
  installations Wireless Display and XPS Viewer.
- **System accounts and services** — none. The script elevates itself but does
  not enable the built-in Administrator account or change logon behaviour.
- **Scheduled tasks** — two logon tasks registered, seven telemetry tasks
  disabled, third-party logon tasks disabled.
- **AppX packages** — consumer apps removed, all users.
- **Symbolic links** — komorebi and AutoHotkey config, `.vimrc`, `.ideavimrc`,
  `.vim`, the shared `.config` entries, vim color schemes, wallpapers, VS Code
  theme extensions.
- **Clone** — `%USERPROFILE%\.config\dotfiles_by_almostlight` holds the dotfiles
  clone and its `themes` submodule. It is kept after the run, so later runs reuse
  it instead of cloning again.
- **Temporary files** — only the script's private `%TEMP%\WindowsSetup-<pid>`
  directory and the staged elevation files are removed; the rest of `%TEMP%` is
  left untouched.

No antivirus exclusions are added.

## What Requires Manual Action

- **Git** must be installed before the first Windows run, because the home
  configuration and theme assets are cloned.
- **Restart** — fonts, language, and the Hyper-V hypervisor only apply after a
  sign-out or reboot. The script does not reboot.
- **Fedora** — the WSL distro asks for a username on first launch.
- **OpenVPN** — place an `.ovpn` profile in `%USERPROFILE%\OpenVPN\config` for
  the autostart entry to connect.

## Troubleshooting

### Script won't run

```powershell
Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process
```

### `Item has already been added` warnings

```
[WARN] Could not run the downloaded setup script: Item has already been added.
Key in dictionary: 'TMP'  Key being added: 'tmp'
```

The shell that started PowerShell holds the same variable twice in different
case, which shells inherited from MSYS2 or Cygwin do (a `TEMP` of
`C:\msys64\tmp` points at one). Windows compares names case-insensitively, so
starting any child process fails. The setup merges the duplicates at startup and
logs a `WARN` naming them, then continues normally. If the warning persists,
start PowerShell outside the MSYS2 environment and re-run.

### Installation failures

- Check the log at `%USERPROFILE%\scripts\setup.<timestamp>.log` and the
  per-step `setup.<timestamp>.<step>.log` files.
- Ensure a stable internet connection and administrator rights; the run
  self-elevates unless `-WhatIf` is used.
- A package that fails repeatedly is logged as a warning. Re-run the script to
  retry only what is still missing.
- A background window that sits at a confirmation prompt is not answered for
  you: the main flow waits for it, logs a heartbeat every five minutes, and
  after 60 minutes fails the step and leaves the window open so you can see what
  it was asking. Nothing is sent to the window, because an Enter key would accept
  the default answer of whatever prompt it hit.

### Symbolic link errors

Local and global config are symlinked. Creating a symlink needs Developer Mode or
administrator rights; the Windows setup runs elevated, but a link that still
cannot be created is logged as a warning for that file where the step handles the
failure, and fails the step where it does not. On Linux, `deploy.sh` links with
`ln -sf` and needs no privileges.

## Contributing

Feel free to open issues or submit improvements!

## Notes

- The deploy script creates a backup of your configuration, but if you're worried
  about your files you should manually back up the existing configuration before
  running any of these scripts.
- This repository is tailored to the original author's environment; adapt as
  needed for your system.
- You might need to log out or reboot for all changes to be applied.

## Additional Resources

- [PowerShell documentation](https://docs.microsoft.com/powershell/)
- [Winget packages](https://winget.run/)
- [komorebi](https://github.com/LGUG2Z/komorebi)
