<#
.SYNOPSIS
    Comprehensive Windows system setup, software installation, and configuration.

.DESCRIPTION
    Runs a complete Windows setup as a sequence of named phases and steps:
    - Package manager (winget) and font installation
    - Software installation via winget
    - MSYS2 development environment (via msys2_setup.ps1)
    - Dotfiles and home configuration deployment
    - PowerToys configuration
    - Hyper-V and WSL platform features enabled by default
    - Wireless Display and XPS Viewer features on full installation
    - OpenVPN GUI autostart and reconnect on full installation
    - Optional Fedora WSL installation
    - System and desktop settings, debloat, and third-party autostart removal

    Shared helpers live in SetupFunctions.ps1 (dot-sourced below). This file
    contains only the setup-specific step functions and the main flow.

.PARAMETER WhatIf
    Shows what would be done without making any changes.

.PARAMETER RunStep
    Internal: when set, runs only the named step (e.g. 'debloat',
    'packages' or 'msys2') and exits. Used to run steps in second terminals in
    parallel with the main provisioning flow.

.PARAMETER AllRecommended
    Internal: passed to -RunStep children so the packages step installs the
    full recommended set when the full installation option was selected.

.PARAMETER FedoraWSL
    Internal: passed to -RunStep children so the system-features window also
    installs Fedora on WSL when that option was selected.

.EXAMPLE
    .\setup.ps1
    Runs the complete Windows setup.

.EXAMPLE
    .\setup.ps1 -WhatIf
    Prints the phases and steps without making changes.

.NOTES
    File Name: setup.ps1
    Author: AlmostLight
    License: As-is

    Requires administrator privileges; self-elevates via UAC if needed.
    Logs are written to %USERPROFILE%\scripts\setup.<timestamp>.log

    When piped in ('irm <raw setup.ps1> | iex') the script has no file of its
    own, so it downloads itself into %TEMP% and re-runs that copy, which lets
    the steps spawn child processes.
#>

[CmdletBinding()]
param (
    [switch]$WhatIf,
    [string]$RunStep,
    [switch]$AllRecommended,
    [switch]$FedoraWSL
)

$ErrorActionPreference = 'Continue'

$Script:RepoRawBase = 'https://raw.githubusercontent.com/almostlight/dotfiles/main'
$Script:RepoCloneUrl = 'git@github.com:almostlight/dotfiles.git'
# HTTPS fallbacks for machines without GitHub SSH credentials
$Script:RepoHttpsUrl = 'https://github.com/almostlight/dotfiles.git'
$Script:ThemesSubmoduleUrl = 'https://github.com/almostlight/themes.git'
# Directory holding this script inside the repository; also the home directory
# and theme assets source used by the deployment steps
$Script:RepoWindowsSubdir = 'windows'
$Script:ScriptUrl = "$Script:RepoRawBase/$Script:RepoWindowsSubdir/setup.ps1"
$Script:PromptTimeoutSeconds = 5
# Winget reports these when a portable or user-scope package is installed from
# an elevated context; the install is then retried with the limited user token
$Script:WingetElevationBlockedExitCodes = @(-1978335107, -1978335215)
$Script:HadErrors = $False
$Script:WhatIf = $WhatIf
$Script:SetupRunId = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
$Script:WorkPath = Join-Path $Env:TEMP "WindowsSetup-$PID"

# App name fragments used to find and disable third-party autostart entries
$Script:AutostartAppPatterns = @(
    'Discord', 'Teams', 'Skype', 'Slack', 'Zoom', 'Spotify', 'Signal',
    'Notion', 'Nextcloud', 'qBittorrent', 'OpenVPN', 'Tailscale', 'HWiNFO',
    'Steam', 'EpicGamesLauncher', 'Adobe', 'OneDrive'
)

#region Bootstrap

function Get-SetupFunctionsPath {
    <#
    .SYNOPSIS
        Locates SetupFunctions.ps1 next to this script, or downloads it.
    .DESCRIPTION
        Checks $PSScriptRoot and the $PSCommandPath directory first; falls
        back to downloading from the raw repository into %TEMP%.
    .EXAMPLE
        . (Get-SetupFunctionsPath)
    #>
    [CmdletBinding()]
    param ()
    $Candidates = @()
    if ($PSScriptRoot) {
        $Candidates += Join-Path $PSScriptRoot 'SetupFunctions.ps1'
    }
    if ($PSCommandPath) {
        $Candidates += Join-Path (Split-Path $PSCommandPath -Parent) 'SetupFunctions.ps1'
    }
    foreach ($Candidate in ($Candidates | Select-Object -Unique)) {
        if (Test-Path $Candidate -PathType Leaf) {
            return $Candidate
        }
    }
    $TempPath = Join-Path $Env:TEMP "SetupFunctions-$PID.ps1"
    Invoke-WebRequest "$Script:RepoRawBase/$Script:RepoWindowsSubdir/SetupFunctions.ps1" `
        -OutFile $TempPath -UseBasicParsing -ErrorAction Stop
    return $TempPath
}

function Test-IsAdministrator {
    <#
    .SYNOPSIS
        Returns $True when the current process runs elevated.
    .EXAMPLE
        if (-not (Test-IsAdministrator)) { ... }
    #>
    [CmdletBinding()]
    param ()
    $Principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $Principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-ElevatedSetup {
    <#
    .SYNOPSIS
        Re-runs this script elevated via UAC and exits with its exit code.
    .DESCRIPTION
        Stages this script plus its companion files (SetupFunctions.ps1,
        msys2_setup.ps1, windows-startup.ps1, and the winget/msys2 package
        lists) into %TEMP%, or downloads them when running from a pipeline, then
        launches an elevated PowerShell.
    .EXAMPLE
        Start-ElevatedSetup
    #>
    [CmdletBinding()]
    param ()
    $ElevatedScript = Join-Path $Env:TEMP "windows-setup-$PID.ps1"
    $StagedFiles = @(
        $ElevatedScript,
        (Join-Path $Env:TEMP 'windows-setup-startup.ps1'),
        (Join-Path $Env:TEMP 'SetupFunctions.ps1'),
        (Join-Path $Env:TEMP 'msys2_setup.ps1'),
        (Join-Path $Env:TEMP 'winget-packages.txt'),
        (Join-Path $Env:TEMP 'msys-packages.txt')
    )
    try {
        if ($PSCommandPath -and (Test-Path $PSCommandPath -PathType Leaf)) {
            Copy-Item $PSCommandPath $ElevatedScript -Force
            $LocalFiles = @(
                @{ Source = Join-Path $PSScriptRoot 'scripts\windows-startup.ps1'; Target = $StagedFiles[1] }
                @{ Source = Join-Path $PSScriptRoot 'SetupFunctions.ps1'; Target = $StagedFiles[2] }
                @{ Source = Join-Path $PSScriptRoot 'msys2_setup.ps1'; Target = $StagedFiles[3] }
                @{ Source = Join-Path $PSScriptRoot 'winget-packages.txt'; Target = $StagedFiles[4] }
                @{ Source = Join-Path $PSScriptRoot 'msys-packages.txt'; Target = $StagedFiles[5] }
            )
            foreach ($File in $LocalFiles) {
                if (Test-Path $File.Source -PathType Leaf) {
                    Copy-Item $File.Source $File.Target -Force
                }
            }
        } else {
            Get-File -Url $Script:ScriptUrl -Out $ElevatedScript
            Get-RawRepositoryFile -RelativePath "$Script:RepoWindowsSubdir/SetupFunctions.ps1" -Out $StagedFiles[2]
            Get-RawRepositoryFile -RelativePath "$Script:RepoWindowsSubdir/msys2_setup.ps1" -Out $StagedFiles[3]
            Get-RawRepositoryFile -RelativePath "$Script:RepoWindowsSubdir/winget-packages.txt" -Out $StagedFiles[4]
            Get-RawRepositoryFile -RelativePath "$Script:RepoWindowsSubdir/msys-packages.txt" -Out $StagedFiles[5]
        }

        $Shell = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
        if (-not $Shell) {
            $Shell = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
        }
        if (-not $Shell) {
            throw 'Could not find PowerShell to run the elevated setup.'
        }

        $Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ElevatedScript`""
        try {
            $Process = Start-Process $Shell -ArgumentList $Arguments -Verb RunAs -Wait -PassThru -ErrorAction Stop
        } catch {
            throw "Could not start the elevated setup. Approve the UAC prompt and try again. $($_.Exception.Message)"
        }
        exit $Process.ExitCode
    } finally {
        foreach ($StagedFile in $StagedFiles) {
            Remove-Item $StagedFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Start-SetupFromTempCopy {
    <#
    .SYNOPSIS
        Runs a downloaded copy of this script from %TEMP% and returns its exit code.
    .DESCRIPTION
        'irm <url> | iex' hands the script over as a string, so $PSCommandPath
        is empty and the steps have no script file to relaunch in child
        processes. This downloads setup.ps1 into %TEMP% and runs that copy with
        -File, so the background steps and the elevated relaunch have a script
        path again. The copy is removed afterwards. Returns the exit code of
        the copy, or $Null when it could not be downloaded or started, so the
        caller can run the steps in this process instead.
    .EXAMPLE
        $Code = Start-SetupFromTempCopy
    #>
    [CmdletBinding()]
    param ()
    $CopyPath = Join-Path $Env:TEMP "windows-setup-piped-$PID.ps1"
    try {
        Get-File -Url $Script:ScriptUrl -Out $CopyPath
    } catch {
        Write-SetupLog -Msg "Could not download a copy of the setup script: $($_.Exception.Message); running the steps in this process" -Type 'WARN'
        return $Null
    }

    $Shell = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $Shell) {
        $Shell = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    }
    if (-not $Shell) {
        Write-SetupLog -Msg "Could not find PowerShell to run $CopyPath; running the steps in this process" -Type 'WARN'
        Remove-Item $CopyPath -Force -ErrorAction SilentlyContinue
        return $Null
    }

    Write-SetupLog -Msg "Running the setup from a downloaded copy at $CopyPath so the steps can start child processes"
    try {
        $Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$CopyPath`""
        $Process = Start-Process $Shell -ArgumentList $Arguments -NoNewWindow -Wait -PassThru -ErrorAction Stop
        return $Process.ExitCode
    } catch {
        Write-SetupLog -Msg "Could not run the downloaded setup script: $($_.Exception.Message); running the steps in this process" -Type 'WARN'
        return $Null
    } finally {
        Remove-Item $CopyPath -Force -ErrorAction SilentlyContinue
    }
}

$SetupFunctionsPath = Get-SetupFunctionsPath
. $SetupFunctionsPath
if ($SetupFunctionsPath -like (Join-Path $Env:TEMP 'SetupFunctions-*.ps1')) {
    Remove-Item $SetupFunctionsPath -Force -ErrorAction SilentlyContinue
}

# A block inherited from an MSYS2 or Cygwin shell can list the same variable
# twice with different casing (TMP and tmp), which makes every Start-Process
# below throw while it copies the environment into the child process
Repair-EnvironmentBlock

# A piped script has no file of its own, so the background steps cannot
# relaunch it in child processes: run a downloaded copy instead
if (-not $WhatIf -and -not $RunStep -and -not $PSCommandPath) {
    $RelaunchExitCode = Start-SetupFromTempCopy
    if ($Null -ne $RelaunchExitCode) {
        exit $RelaunchExitCode
    }
}

if (-not $WhatIf -and -not $RunStep -and -not (Test-IsAdministrator)) {
    Start-ElevatedSetup
}

#endregion

#region Small local helpers

function Resolve-CompanionScript {
    <#
    .SYNOPSIS
        Finds a companion script next to this script or in %TEMP%.
    .DESCRIPTION
        Used for files that are staged into %TEMP% by the elevated relaunch.
    .PARAMETER Name
        File name relative to $PSScriptRoot.
    .PARAMETER TempName
        File name in %TEMP% when it differs from -Name.
    .EXAMPLE
        $Path = Resolve-CompanionScript -Name 'msys2_setup.ps1'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Name,
        [string]$TempName = $Name
    )
    if ($PSScriptRoot) {
        $Local = Join-Path $PSScriptRoot $Name
        if (Test-Path $Local -PathType Leaf) {
            return $Local
        }
    }
    $Temp = Join-Path $Env:TEMP $TempName
    if (Test-Path $Temp -PathType Leaf) {
        return $Temp
    }
    return $Null
}

function Read-YesNoChoice {
    <#
    .SYNOPSIS
        Asks a yes/no question with a timed default of 'n'.
    .PARAMETER Prompt
        Question text.
    .EXAMPLE
        $All = Read-YesNoChoice -Prompt 'Install all recommended packages? [y/N]'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Prompt
    )
    $Response = Read-TimedChoice -Prompt $Prompt -Default 'n' -TimeoutSeconds $Script:PromptTimeoutSeconds
    if ($Response -eq 'y') {
        return $True
    }
    if ($Response -and $Response -ne 'n') {
        Write-SetupLog -Msg "Unrecognized choice '$Response'; defaulting to 'n'" -Type 'WARN'
    }
    return $False
}

function Get-AutostartPatternRegex {
    <#
    .SYNOPSIS
        Builds the case-insensitive regex matching autostart app names.
    .EXAMPLE
        $Pattern = Get-AutostartPatternRegex
    #>
    [CmdletBinding()]
    param ()
    if (-not $Script:AutostartAppPatterns -or $Script:AutostartAppPatterns.Count -eq 0) {
        return '(?!)'  # never-match guard: an empty pattern list must not match everything
    }
    return '(?i)(' + (($Script:AutostartAppPatterns |
        ForEach-Object { [Regex]::Escape($_) }) -join '|') + ')'
}

#endregion

#region Package manager and fonts

function Install-WingetCli {
    <#
    .SYNOPSIS
        Installs the winget package manager (App Installer) if missing.
    .EXAMPLE
        Install-WingetCli
    #>
    [CmdletBinding()]
    param ()
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        $Pkg = Join-Path $Script:Downloads 'winget.msixbundle'
        Get-File -Url 'https://aka.ms/getwinget' -Out $Pkg -WorkPath $Script:WorkPath
        Add-AppxPackage $Pkg
        Start-Sleep -Seconds 5
    }
}

function Install-FontFiles {
    <#
    .SYNOPSIS
        Copies font files into %WINDIR%\Fonts and registers them.
    .PARAMETER FontFiles
        FileInfo objects of the font files to install.
    .EXAMPLE
        Install-FontFiles -FontFiles $Files
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [array]$FontFiles
    )
    $FontsPath = Join-Path $Env:WINDIR 'Fonts'
    $FontRegistryPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'

    foreach ($FontFile in $FontFiles) {
        $Target = Join-Path $FontsPath $FontFile.Name
        if (-not (Test-Path $Target -PathType Leaf)) {
            Copy-Item $FontFile.FullName $Target
        }

        $FontType = switch ([IO.Path]::GetExtension($FontFile.Name).ToLowerInvariant()) {
            '.otf' { 'OpenType' }
            default { 'TrueType' }
        }
        $FontDisplayName = "$([IO.Path]::GetFileNameWithoutExtension($FontFile.Name)) ($FontType)"
        New-ItemProperty `
            -Path $FontRegistryPath `
            -Name $FontDisplayName `
            -Value $FontFile.Name `
            -PropertyType String `
            -Force | Out-Null
    }
}

function Set-WindowsTerminalFont {
    <#
    .SYNOPSIS
        Sets FiraCode Nerd Font Mono as the Windows Terminal default font.
    .DESCRIPTION
        Edits profiles.defaults.font in every existing Windows Terminal
        settings.json via regex (the file may contain comments).
    .EXAMPLE
        Set-WindowsTerminalFont
    #>
    [CmdletBinding()]
    param ()
    $SettingsPaths = @(
        (Join-Path $Env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json'),
        (Join-Path $Env:LOCALAPPDATA 'Microsoft\Windows Terminal\settings.json')
    ) | Where-Object { Test-Path $_ -PathType Leaf }

    if (-not $SettingsPaths) {
        Write-SetupLog -Msg 'Windows Terminal settings were not found; skipping terminal font configuration' -Type 'WARN'
        return
    }

    foreach ($SettingsPath in $SettingsPaths) {
        $Settings = Get-Content $SettingsPath -Raw
        $DefaultsPattern = '(?s)("profiles"\s*:\s*\{\s*"defaults"\s*:\s*\{)(.*?)("list"\s*:)'
        $DefaultsMatch = [regex]::Match($Settings, $DefaultsPattern)
        if (-not $DefaultsMatch.Success) {
            throw "Could not locate Windows Terminal profiles.defaults in $SettingsPath"
        }

        $Defaults = $DefaultsMatch.Groups[2].Value
        $FontPattern = '(?s)"font"\s*:\s*\{.*?\}'
        if ([regex]::IsMatch($Defaults, $FontPattern)) {
            $Defaults = [regex]::Replace(
                $Defaults,
                $FontPattern,
                '"font": { "face": "FiraCode Nerd Font Mono" }',
                1
            )
        } else {
            $Defaults = "`n            `"font`": { `"face`": `"FiraCode Nerd Font Mono`" }," + $Defaults
        }

        $Settings = $Settings.Substring(0, $DefaultsMatch.Groups[2].Index) +`
            $Defaults +`
            $Settings.Substring($DefaultsMatch.Groups[2].Index + $DefaultsMatch.Groups[2].Length)
        Set-Content $SettingsPath $Settings -Encoding utf8
        Write-SetupLog -Msg "Set Windows Terminal default font to FiraCode Nerd Font Mono in $SettingsPath"
    }
}

function Install-Fonts {
    <#
    .SYNOPSIS
        Installs FiraCode Nerd Font and Bai Jamjuree system-wide.
    .DESCRIPTION
        Skips when both fonts are already present. Downloads FiraCode from the
        nerd-fonts release and Bai Jamjuree from google/fonts, registers the
        fonts, sets the Segoe UI font substitution, and configures Windows
        Terminal. Temporary archives are cleaned up in a finally block.
    .EXAMPLE
        Install-Fonts
    #>
    [CmdletBinding()]
    param ()
    $FontsPath = Join-Path $Env:WINDIR 'Fonts'

    $FiraCodeFonts = Get-ChildItem $FontsPath -File | Where-Object { $_.Name -like 'FiraCodeNerdFont*.ttf' }
    $BaiJamjureeFonts = Get-ChildItem $FontsPath -File |
        Where-Object { $_.Name -like '*BaiJamjuree*.ttf' -or $_.Name -like '*BaiJamjuree*.otf' }

    if ($FiraCodeFonts.Count -gt 0 -and $BaiJamjureeFonts.Count -gt 0) {
        Write-SetupLog -Msg 'FiraCode Nerd Font and Bai Jamjuree fonts are already installed, skipping font installation'
        Write-SetupLog -Msg 'Set the Windows UI font substitution to FiraCode Nerd Font; sign out or restart to apply it'
        Set-WindowsTerminalFont
        return
    }

    $FontArchive = Join-Path $Script:Downloads 'WindowsSetup-fonts'
    $FiraCodeArchive = Join-Path $Script:Downloads 'FiraCode.zip'

    try {
        $FiraCodeAsset = Get-LatestGitHubAsset -Repository 'ryanoasis/nerd-fonts' -AssetName 'FiraCode.zip'
        Get-File -Url $FiraCodeAsset.Url -Out $FiraCodeArchive -ExpectedSha256 $FiraCodeAsset.Sha256 -WorkPath $Script:WorkPath

        if (Test-Path $FontArchive) {
            Remove-Item $FontArchive -Recurse -Force
        }
        New-Item -ItemType Directory -Force -Path $FontArchive | Out-Null

        $FiraCodeDirectory = Join-Path $FontArchive 'FiraCode'
        $BaiJamjureeDirectory = Join-Path $FontArchive 'BaiJamjuree'
        Expand-Archive $FiraCodeArchive $FiraCodeDirectory -Force

        New-Item -ItemType Directory -Force -Path $BaiJamjureeDirectory | Out-Null
        $BaiJamjureeAssets = Invoke-RestMethod `
            'https://api.github.com/repos/google/fonts/contents/ofl/baijamjuree' `
            -Headers @{ 'User-Agent' = 'WindowsSetup' } |`
            Where-Object { $_.Name -match '\.(ttf|otf)$' }
        foreach ($Asset in $BaiJamjureeAssets) {
            Get-File -Url "https://raw.githubusercontent.com/google/fonts/main/ofl/baijamjuree/$($Asset.Name)" `
                -Out (Join-Path $BaiJamjureeDirectory $Asset.Name) -WorkPath $Script:WorkPath
        }

        $FiraCodeFiles = Get-ChildItem $FiraCodeDirectory -Recurse -File |
            Where-Object { $_.Name -like 'FiraCodeNerdFont*.ttf' }
        $BaiJamjureeFiles = Get-ChildItem $BaiJamjureeDirectory -Recurse -File |
            Where-Object { $_.Extension -in @('.ttf', '.otf') }

        if (-not $FiraCodeFiles) {
            throw 'FiraCode Nerd Font files were not found in the downloaded archive.'
        }
        if (-not $BaiJamjureeFiles) {
            throw 'Bai Jamjuree font files were not found in the downloaded archive.'
        }

        Install-FontFiles (@($FiraCodeFiles) + @($BaiJamjureeFiles))

        $FontSubstitutesPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\FontSubstitutes'
        New-Item -Path $FontSubstitutesPath -Force | Out-Null
        New-ItemProperty `
            -Path $FontSubstitutesPath `
            -Name 'Segoe UI' `
            -Value 'FiraCode Nerd Font' `
            -PropertyType String `
            -Force | Out-Null

        Write-SetupLog -Msg 'Installed FiraCode NF, FiraCode Mono NF, and Bai Jamjuree system-wide'
        Write-SetupLog -Msg 'Set the Windows UI font substitution to FiraCode Nerd Font; sign out or restart to apply it'

        Set-WindowsTerminalFont
    } finally {
        Remove-Item $FontArchive -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item $FiraCodeArchive -Force -ErrorAction SilentlyContinue
    }
}

#endregion

#region Winget packages

function Invoke-WingetInstallWithKeepAlive {
    <#
    .SYNOPSIS
        Runs a silent winget install or upgrade, nudging stdin so it cannot stall.
    .DESCRIPTION
        Returns the winget process exit code.
    .PARAMETER Id
        Winget package ID, e.g. 'Git.Git'.
    .PARAMETER Upgrade
        Upgrade the installed package instead of installing it.
    .EXAMPLE
        $Code = Invoke-WingetInstallWithKeepAlive -Id 'Git.Git'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Id,
        [switch]$Upgrade
    )
    $WingetVerb = if ($Upgrade) { 'upgrade' } else { 'install' }
    $WingetPath = (Get-Command winget -ErrorAction Stop).Source
    $StartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $StartInfo.FileName = $WingetPath
    $StartInfo.Arguments = "$WingetVerb -e --id `"$Id`" --silent --accept-package-agreements --accept-source-agreements"
    $StartInfo.UseShellExecute = $False
    $StartInfo.RedirectStandardInput = $True

    $Process = New-Object System.Diagnostics.Process
    $Process.StartInfo = $StartInfo
    try {
        if (-not $Process.Start()) {
            throw "Could not start winget for $Id"
        }
        while (-not $Process.WaitForExit(15000)) {
            $Process.StandardInput.WriteLine()
            $Process.StandardInput.Flush()
        }
        return $Process.ExitCode
    } finally {
        $Process.StandardInput.Close()
        $Process.Dispose()
    }
}

function ConvertFrom-WingetListOutput {
    <#
    .SYNOPSIS
        Parses winget list table output into a package ID to update map.
    .DESCRIPTION
        Column offsets are read from the table header, so IDs come from the Id
        column instead of the first token of each line. Returns a hashtable
        keyed by package ID whose value is the newer version offered in the
        Available column, or an empty string when the package is up to date.
    .PARAMETER Text
        Raw winget list output.
    .EXAMPLE
        $Packages = ConvertFrom-WingetListOutput -Text $Output
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )
    $Packages = @{}
    $Lines = $Text -split '\r?\n'
    $HeaderIndex = -1
    $IdStart = 0
    $VersionStart = 0
    $AvailableStart = 0
    $HeaderPattern = '^Name\s+(?<Id>Id)\s+(?<Version>Version)\s+(?<Available>Available)\s*$'
    for ($Index = 0; $Index -lt $Lines.Count; $Index++) {
        $Header = [regex]::Match($Lines[$Index], $HeaderPattern)
        if ($Header.Success) {
            $HeaderIndex = $Index
            $IdStart = $Header.Groups['Id'].Index
            $VersionStart = $Header.Groups['Version'].Index
            $AvailableStart = $Header.Groups['Available'].Index
            break
        }
    }
    if ($HeaderIndex -lt 0) {
        Write-SetupLog -Msg 'Could not find the winget list column header, so no installed packages were read' -Type 'WARN'
        return $Packages
    }

    for ($Index = $HeaderIndex + 1; $Index -lt $Lines.Count; $Index++) {
        $Line = $Lines[$Index]
        if (-not $Line.Trim()) { continue }
        if ($Line.Trim() -match '^-+$') { continue }
        if ($Line.Length -le $IdStart) { continue }
        $Id = $Line.Substring($IdStart, [Math]::Min($VersionStart, $Line.Length) - $IdStart).Trim()
        if (-not $Id) { continue }
        $Available = if ($Line.Length -gt $AvailableStart) { $Line.Substring($AvailableStart).Trim() } else { '' }
        $Packages[$Id] = $Available
    }
    return $Packages
}

function Get-InstalledWingetPackages {
    <#
    .SYNOPSIS
        Lists installed winget-source packages with their available update.
    .DESCRIPTION
        Admin context does not see user-installed packages (e.g. Spotify), so
        winget list --source winget is run via a hidden powershell.exe process;
        the current context is used when that returns nothing. Returns a
        hashtable keyed by package ID whose value is the available newer
        version, or an empty string when the package is up to date.
    .EXAMPLE
        $Packages = Get-InstalledWingetPackages
    #>
    [CmdletBinding()]
    param ()
    $WingetPath = (Get-Command winget -ErrorAction Stop).Source
    $PowershellPath = Join-Path $Env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    $Command = $WingetPath + ' list --source winget --accept-source-agreements --disable-interactivity'
    $Base64Command = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $Arguments = '-NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + $Base64Command

    $Output = ''
    $TempOutput = Join-Path $Env:TEMP "winget-list-user-$PID.txt"
    try {
        $Process = Start-Process -FilePath $PowershellPath -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $TempOutput
        if ($Process.ExitCode -eq 0 -and (Test-Path $TempOutput)) {
            $Output = [string](Get-Content $TempOutput -Raw)
        }
    } catch {
        Write-SetupLog -Msg ("Failed to get user installed packages: {0}" -f $_.Exception.Message) -Type 'WARN'
    } finally {
        Remove-Item $TempOutput -Force -ErrorAction SilentlyContinue
    }

    $Packages = ConvertFrom-WingetListOutput -Text $Output
    if ($Packages.Count -eq 0) {
        Write-SetupLog -Msg 'User context winget list returned no packages, falling back to admin context' -Type 'WARN'
        $Output = winget list --source winget --accept-source-agreements --disable-interactivity 2>$Null | Out-String
        $Packages = ConvertFrom-WingetListOutput -Text $Output
    }
    return $Packages
}

function Invoke-WingetLimited {
    <#
    .SYNOPSIS
        Runs winget with the limited (non-elevated) user token.
    .DESCRIPTION
        A child process inherits elevation, so winget is started from a
        temporary scheduled task registered with -RunLevel Limited instead. The
        task is removed afterwards. Returns the winget exit code as a signed
        integer, which is how winget itself reports it.
    .PARAMETER Arguments
        Winget arguments, e.g. 'install -e --id Benbuck.RBTray --silent'.
    .PARAMETER TimeoutSeconds
        How long to wait for the task to finish before giving up.
    .EXAMPLE
        $Code = Invoke-WingetLimited -Arguments 'install -e --id Benbuck.RBTray'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Arguments,
        [int]$TimeoutSeconds = 1800
    )
    $WingetPath = (Get-Command winget -ErrorAction Stop).Source
    $PowershellPath = Join-Path $Env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $TaskName = "WindowsSetup-winget-$PID"

    $Command = $WingetPath + ' ' + $Arguments
    $Base64Command = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $TaskArguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ' + $Base64Command

    $Action = New-ScheduledTaskAction -Execute $PowershellPath -Argument $TaskArguments
    $Principal = New-ScheduledTaskPrincipal `
        -UserId "$Env:USERDOMAIN\$Env:USERNAME" `
        -LogonType Interactive `
        -RunLevel Limited
    $TaskSettings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -ExecutionTimeLimit ([TimeSpan]::FromSeconds($TimeoutSeconds))

    try {
        Register-ScheduledTask `
            -TaskName $TaskName `
            -Action $Action `
            -Principal $Principal `
            -Settings $TaskSettings `
            -Force | Out-Null
        Start-ScheduledTask -TaskName $TaskName

        $Deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while ((Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue).State -eq 'Running') {
            if ((Get-Date) -gt $Deadline) {
                throw "Timed out after $TimeoutSeconds seconds running winget '$Arguments' without admin privileges"
            }
            Start-Sleep -Seconds 5
        }

        # The task scheduler keeps the exit code as an unsigned 32-bit value,
        # while winget reports the same bits as a negative number
        $ExitCode = [Int64](Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction Stop).LastTaskResult
        if ($ExitCode -ge 2147483648) {
            $ExitCode -= 4294967296
        }
        return [Int32]$ExitCode
    } finally {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$False -ErrorAction SilentlyContinue
    }
}

function Install-PackageNonElevated {
    <#
    .SYNOPSIS
        Installs or upgrades one package with the limited user token.
    .DESCRIPTION
        Portable and user-scope packages, and Spotify's installer, are not
        permitted or fail in the elevated context. Treats exit codes 0, 1, 43,
        and -1978335189 as success.
    .PARAMETER Id
        Winget package ID.
    .PARAMETER Upgrade
        Upgrade the installed package instead of installing it.
    .EXAMPLE
        Install-PackageNonElevated -Id 'Spotify.Spotify'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Id,
        [switch]$Upgrade
    )
    $WingetVerb = if ($Upgrade) { 'upgrade' } else { 'install' }
    Write-SetupLog -Msg "$WingetVerb $Id (without admin privileges)"

    try {
        $ExitCode = Invoke-WingetLimited -Arguments `
            "$WingetVerb -e --id $Id --silent --accept-package-agreements --accept-source-agreements"
        # 0 = success; 1 = general success in some winget versions;
        # 43 (0x2B) and -1978335189 (0x8A15002B) = no newer version available
        if ($ExitCode -ne 0 -and $ExitCode -ne -1978335189 -and
            $ExitCode -ne 43 -and $ExitCode -ne 1) {
            Write-SetupLog -Msg "Non-elevated winget $WingetVerb failed for $Id with exit code $ExitCode" -Type 'WARN'
        }
    } catch {
        Write-SetupLog -Msg ("Failed to run non-elevated winget {0} for {1}: {2}" -f $WingetVerb, $Id, $_.Exception.Message) -Type 'WARN'
    }
}

function Install-SetupPackage {
    <#
    .SYNOPSIS
        Installs or upgrades one winget package with retries on transient errors.
    .DESCRIPTION
        Exit codes 0 and -1978335189 count as success (installed/up-to-date).
        -1978335146 and -1978335212 are retried up to 3 times; other failures
        are logged as warnings without aborting the setup.
    .PARAMETER Id
        Winget package ID.
    .PARAMETER Upgrade
        Upgrade the installed package instead of installing it.
    .EXAMPLE
        Install-SetupPackage -Id 'Git.Git'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Id,
        [switch]$Upgrade
    )
    $Action = if ($Upgrade) { 'Upgrading' } else { 'Installing' }
    $Result = if ($Upgrade) { 'upgraded' } else { 'installed' }
    Write-SetupLog -Msg "$Action $Id"

    $MaxRetries = 3
    $RetryCount = 0
    $Attempts = 0
    $LastExitCode = -1

    while ($RetryCount -lt $MaxRetries) {
        $Attempts++
        $ExitCode = Invoke-WingetInstallWithKeepAlive -Id $Id -Upgrade:$Upgrade
        $LastExitCode = $ExitCode

        if ($ExitCode -eq 0 -or $ExitCode -eq -1978335189) {
            Write-SetupLog -Msg "Package $Id $Result or already up-to-date"
            return
        }

        # Winget will not install portable and user-scope packages from an
        # elevated context, so retry those with the limited user token
        if ($Script:WingetElevationBlockedExitCodes -contains $ExitCode) {
            Write-SetupLog -Msg "Winget requires a non-elevated context for $Id (exit code $ExitCode), retrying with the limited user token" -Type 'WARN'
            Install-PackageNonElevated -Id $Id -Upgrade:$Upgrade
            return
        }

        if ($ExitCode -eq -1978335146 -or $ExitCode -eq -1978335212) {
            $RetryCount++
            Write-SetupLog -Msg "Winget failed for $Id with exit code $ExitCode, retry $RetryCount/$MaxRetries..." -Type 'WARN'
            Start-Sleep -Seconds 10

            # Presence only proves an install; an upgraded package was already
            # present, so an upgrade has to be retried instead of assumed done
            if (-not $Upgrade) {
                $Installed = $Null | & winget list --exact --id $Id `
                    --accept-source-agreements --disable-interactivity 2>&1 |
                    Out-String
                if ($Installed -match '(?im)\b$([regex]::Escape($Id))\b') {
                    Write-SetupLog -Msg "Package $Id installed successfully on retry"
                    return
                }
            }
        } else {
            break
        }
    }

    if ($LastExitCode -ne 0 -and $LastExitCode -ne -1978335189) {
        Write-SetupLog -Msg "Winget failed for $Id with exit code $LastExitCode after $Attempts attempt(s)" -Type 'WARN'
    }
}

function Install-Packages {
    <#
    .SYNOPSIS
        Installs the missing winget packages and, on a full installation,
        upgrades the outdated ones.
    .DESCRIPTION
        With -AllRecommended, every non-commented package in the list is
        considered and installed packages are upgraded; otherwise only the
        strictly necessary packages are installed and nothing installed is
        touched. The installed state comes from one winget list --source winget
        call: listed packages that are missing are installed and listed
        packages that are present are skipped. With -AllRecommended, every
        installed package with a newer version in the Available column is
        upgraded, including packages that are not in the list. Spotify is
        installed non-elevated.
    .PARAMETER AllRecommended
        Install all recommended packages instead of the minimal set, and
        upgrade the installed ones.
    .EXAMPLE
        Install-Packages -AllRecommended
    #>
    [CmdletBinding()]
    param (
        [switch]$AllRecommended
    )
    $PackageList = Join-Path $Env:TEMP 'WindowsSetup-winget-packages.txt'
    $StrictlyNecessaryPackages = @(
        'LGUG2Z.komorebi',
        'LGUG2Z.whkd',
        'AutoHotkey.AutoHotkey',
        'Microsoft.PowerToys',
        'Microsoft.PowerShell',
        'MSYS2.MSYS2'
    )

    try {
        # Prefer the local repository copy (raw download 404s when the repo is private)
        $LocalPackageList = Resolve-CompanionScript -Name 'winget-packages.txt'
        if ($LocalPackageList) {
            Copy-Item $LocalPackageList $PackageList -Force
        } else {
            Get-RawRepositoryFile -RelativePath "$Script:RepoWindowsSubdir/winget-packages.txt" -Out $PackageList -WorkPath $Script:WorkPath
        }

        $AllRecommendedPackages = Get-Content $PackageList |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith('#') }

        $WantedPackages = @(if ($AllRecommended) { $AllRecommendedPackages } else { $StrictlyNecessaryPackages })

        # One winget list call, in user context, to speed up checking: admin
        # context does not see user-installed packages like Spotify
        $InstalledPackages = @{}
        try {
            $InstalledPackages = Get-InstalledWingetPackages
        } catch {
            Write-SetupLog -Msg ("Could not get list of installed packages: {0}" -f $_.Exception.Message) -Type 'WARN'
        }

        $MissingPackages = @($WantedPackages | Where-Object { -not $InstalledPackages.ContainsKey($_) })
        # Upgrades belong to the full installation; the minimal set leaves
        # installed packages at the version that is already there
        $OutdatedPackages = @()
        if ($AllRecommended) {
            $OutdatedPackages = @($InstalledPackages.Keys |
                Where-Object { $InstalledPackages[$_] } |
                Sort-Object)
        }

        Write-SetupLog -Msg ("{0} of {1} listed package(s) to install: {2}" -f
            $MissingPackages.Count, $WantedPackages.Count,
            $(if ($MissingPackages.Count -gt 0) { $MissingPackages -join ', ' } else { 'none' }))
        if ($AllRecommended) {
            Write-SetupLog -Msg ("{0} installed package(s) to upgrade: {1}" -f
                $OutdatedPackages.Count,
                $(if ($OutdatedPackages.Count -gt 0) { $OutdatedPackages -join ', ' } else { 'none' }))
        } else {
            Write-SetupLog -Msg 'Skipping package upgrades (full installation not selected)'
        }

        foreach ($PackageId in $MissingPackages) {
            if ($PackageId -eq 'Spotify.Spotify') {
                Install-PackageNonElevated -Id $PackageId
            } else {
                Install-SetupPackage -Id $PackageId
            }
        }

        foreach ($PackageId in $OutdatedPackages) {
            Write-SetupLog -Msg "Update available for $PackageId`: $($InstalledPackages[$PackageId])"
            if ($PackageId -eq 'Spotify.Spotify') {
                Install-PackageNonElevated -Id $PackageId -Upgrade
            } else {
                Install-SetupPackage -Id $PackageId -Upgrade
            }
        }
    } finally {
        Remove-Item $PackageList -Force -ErrorAction SilentlyContinue
    }
}

#endregion

#region MSYS2 and dotfiles

function Invoke-Msys2Setup {
    <#
    .SYNOPSIS
        Runs msys2_setup.ps1 and fails the step when it exits non-zero.
    .DESCRIPTION
        Output goes to the console this step runs in, so the window the step
        owns shows the pacman and toolchain progress. msys2_setup.ps1 keeps its
        own log at scripts\msys2_setup.log, which is read back on failure.
    .EXAMPLE
        Invoke-Msys2Setup
    #>
    [CmdletBinding()]
    param ()
    $Msys2SetupScript = Resolve-CompanionScript -Name 'msys2_setup.ps1'
    if (-not $Msys2SetupScript) {
        Write-SetupLog -Msg 'MSYS2 setup script not found, skipping developer environment configuration' -Type 'WARN'
        return
    }

    Write-SetupLog -Msg 'Invoking MSYS2 setup script...'
    $Msys2Log = Join-Path $Script:ScriptsPath 'msys2_setup.log'
    $Shell = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $Shell) {
        $Shell = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    }
    if (-not $Shell) {
        throw 'Could not find PowerShell to run the MSYS2 setup.'
    }

    & $Shell -NoProfile -ExecutionPolicy Bypass -File $Msys2SetupScript
    if ($LASTEXITCODE -ne 0) {
        Write-SetupLog -Msg "MSYS2 setup script failed with exit code $LASTEXITCODE" -Type 'ERROR'
        if (Test-Path -LiteralPath $Msys2Log -PathType Leaf) {
            $ErrorContent = Get-Content -LiteralPath $Msys2Log -Tail 20
            Write-SetupLog -Msg "MSYS2 setup last 20 lines of $Msys2Log`: $($ErrorContent -join '; ')" -Type 'ERROR'
        }
        throw 'MSYS2 setup failed'
    }

    Write-SetupLog -Msg 'MSYS2 setup completed successfully' -Type 'SUCCESS'
}

function Install-Vimrc {
    <#
    .SYNOPSIS
        Downloads .vimrc from the dotfiles repository when missing.
    .EXAMPLE
        Install-Vimrc
    #>
    [CmdletBinding()]
    param ()
    $VimrcSource = Join-Path $Script:BasePath '.vimrc'
    $VimrcUrl = 'https://raw.githubusercontent.com/almostlight/dotfiles/main/common/home/.vimrc'

    if (Test-Path $VimrcSource) {
        Write-SetupLog -Msg "vimrc already exists at $VimrcSource"
    } else {
        Write-SetupLog -Msg 'Downloading .vimrc from dotfiles...'
        Get-File -Url $VimrcUrl -Out $VimrcSource -WorkPath $Script:WorkPath
        Write-SetupLog -Msg "Downloaded .vimrc to $VimrcSource" -Type 'SUCCESS'
    }
}

#endregion

#region PowerToys and WSL

function Set-PowerToysConfiguration {
    <#
    .SYNOPSIS
        Enables/disables PowerToys modules and sets the PowerLauncher hotkey.
    .DESCRIPTION
        Stops PowerToys, toggles modules via PowerToys.Settings.CLI.exe,
        writes Alt+Space as the PowerLauncher hotkey, then restarts PowerToys.
    .EXAMPLE
        Set-PowerToysConfiguration
    #>
    [CmdletBinding()]
    param ()
    $PowerToysCli = Join-Path $Env:LOCALAPPDATA 'PowerToys\bin\PowerToys.Settings.CLI.exe'
    $PowerToysExe = Join-Path $Env:LOCALAPPDATA 'PowerToys\PowerToys.exe'

    if (-not (Test-Path $PowerToysCli)) {
        Write-SetupLog -Msg "PowerToys CLI not found at $PowerToysCli, skipping PowerToys configuration" -Type 'WARN'
        return
    }

    $PowerToysRunning = @(Get-Process -Name 'PowerToys' -ErrorAction SilentlyContinue)
    if ($PowerToysRunning) {
        Write-SetupLog -Msg 'Stopping PowerToys to configure modules...'
        foreach ($Process in $PowerToysRunning) {
            Stop-Process -Id $Process.Id -Force -ErrorAction Stop
        }
        Start-Sleep -Seconds 3
    }

    Write-SetupLog -Msg 'Configuring PowerToys modules...'
    foreach ($Module in @('PowerLauncher', 'AutoHideCursor', 'PowerAccent', 'PowerPreview', 'RegistryPreview')) {
        & $PowerToysCli enable $Module
        if ($LASTEXITCODE -ne 0) {
            throw "PowerToys failed to enable $Module with exit code $LASTEXITCODE"
        }
    }
    foreach ($Module in @('FancyZones', 'Workspaces', 'AltWindowCycle')) {
        & $PowerToysCli disable $Module
        if ($LASTEXITCODE -ne 0) {
            throw "PowerToys failed to disable $Module with exit code $LASTEXITCODE"
        }
    }

    Write-SetupLog -Msg 'Setting PowerLauncher hotkey to Alt+Space...'
    $SettingsConfigured = $False
    $SettingsPath = Join-Path $Env:LOCALAPPDATA 'Microsoft\PowerToys\PowerToys Run\settings.json'
    if (Test-Path $SettingsPath) {
        $CurrentSettings = Get-Content $SettingsPath -Raw | ConvertFrom-Json
        if (-not $CurrentSettings.Properties) {
            $CurrentSettings | Add-Member -MemberType NoteProperty -Name Properties -Value ([pscustomobject]@{})
        }
        $CurrentSettings.Properties.open_powerlauncher = @{ win=$False; ctrl=$False; alt=$True; shift=$False; code=32; key='' }
        $CurrentSettings | ConvertTo-Json -Depth 10 | Set-Content $SettingsPath -Encoding utf8
        $SettingsConfigured = $True
    }
    $SettingsPath2 = Join-Path $Env:LOCALAPPDATA 'Microsoft\PowerToys\PowerToys.Run\settings.json'
    if (Test-Path $SettingsPath2) {
        $CurrentSettings = Get-Content $SettingsPath2 -Raw | ConvertFrom-Json
        $CurrentSettings.hotkey = @{ win=$False; ctrl=$False; alt=$True; shift=$False; code=32 }
        $CurrentSettings.enabled = $True
        $CurrentSettings | ConvertTo-Json -Depth 10 | Set-Content $SettingsPath2 -Encoding utf8
        $SettingsConfigured = $True
    }
    if (-not $SettingsConfigured) {
        throw 'PowerLauncher settings file was not found'
    }

    Write-SetupLog -Msg 'Restarting PowerToys...'
    if (-not (Test-Path $PowerToysExe -PathType Leaf)) {
        throw "PowerToys executable was not found: $PowerToysExe"
    }
    Start-Process $PowerToysExe -ErrorAction Stop | Out-Null
    Start-Sleep -Seconds 5
    if (-not (Get-Process -Name 'PowerToys' -ErrorAction SilentlyContinue)) {
        throw 'PowerToys did not start after configuration'
    }

    Write-SetupLog -Msg 'PowerToys configuration complete'
}

function Install-FedoraWsl {
    <#
    .SYNOPSIS
        Installs Fedora on WSL when requested and not already present.
    .PARAMETER Install
        Whether Fedora WSL installation was requested.
    .EXAMPLE
        Install-FedoraWsl -Install
    #>
    [CmdletBinding()]
    param (
        [switch]$Install
    )
    if (-not $Install) {
        Write-SetupLog -Msg 'Skipping Fedora WSL installation'
        return
    }
    Write-SetupLog -Msg 'Installing Fedora on WSL'

    if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) {
        Write-SetupLog -Msg 'WSL is not installed. Please install WSL first.' -Type 'WARN'
        return
    }

    $Distros = (wsl --list --quiet 2>$Null) -join '' -replace '\x00', ''
    if ($Distros -match 'Fedora') {
        Write-SetupLog -Msg 'Fedora is already installed on WSL'
        return
    }

    Write-SetupLog -Msg 'Downloading and installing Fedora via WSL...'
    wsl --install -d Fedora
    if ($LASTEXITCODE -ne 0) {
        throw "Fedora WSL installation failed with exit code $LASTEXITCODE"
    }
    Write-SetupLog -Msg 'Fedora installed on WSL successfully'
}

#endregion

#region Optional Windows features

function Enable-OptionalWindowsFeatures {
    <#
    .SYNOPSIS
        Enables the Wireless Display and XPS Viewer features on full installs.
    .DESCRIPTION
        Enables the WirelessDisplay and XPS-Viewer optional features via
        dism.exe /norestart when the full installation option was selected.
        Skips features that are already enabled, and skips with a warning
        any feature that is not available on the current system build.
        A restart is required to finish enabling. Requires elevation.
    .PARAMETER Install
        Whether the full installation option was selected.
    .EXAMPLE
        Enable-OptionalWindowsFeatures -Install
    #>
    [CmdletBinding()]
    param (
        [switch]$Install
    )
    if (-not $Install) {
        Write-SetupLog -Msg 'Skipping Wireless Display and XPS Viewer installation (full installation not selected)'
        return
    }
    $Features = @(
        'WirelessDisplay'
        'XPS-Viewer'
    )
    # Some features (e.g. WirelessDisplay on newer Windows 11 builds) do not
    # exist on every system; the state map simply omits those, so skip them.
    $FeatureStates = Get-WindowsFeatureStateMap
    foreach ($Feature in $Features) {
        if (-not $FeatureStates.ContainsKey($Feature)) {
            Write-SetupLog -Msg "Windows feature not available on this system, skipping: $Feature" -Type 'WARN'
            continue
        }
        $State = $FeatureStates[$Feature]
        if ($State -match '(?i)^(Enabled|Enable Pending)') {
            Write-SetupLog -Msg "Windows feature already enabled: $Feature ($State)"
            continue
        }
        Write-SetupLog -Msg "Enabling Windows feature: $Feature"
        & dism.exe /online /enable-feature /featurename:$Feature /all /norestart | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "dism could not enable $Feature (exit code $LASTEXITCODE)"
        }
        Write-SetupLog -Msg "Enabled Windows feature: $Feature (restart required to finish)" -Type 'SUCCESS'
    }
}

#endregion

#region Home configuration and startup

function Get-SetupRepository {
    <#
    .SYNOPSIS
        Returns the local clone of the dotfiles repository, cloning if missing.
    .DESCRIPTION
        The clone lives under .config in the user profile and provides both the
        Windows home configuration and the themes submodule.
    .EXAMPLE
        $RepoDir = Get-SetupRepository
    #>
    [CmdletBinding()]
    param ()
    $RepoDir = Join-Path $Script:BasePath '.config\dotfiles_by_almostlight'

    if (-not (Test-Path $RepoDir)) {
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
            throw 'Git is required to clone the dotfiles repository'
        }
        Write-SetupLog -Msg 'Cloning repository with git over SSH'
        & git clone $Script:RepoCloneUrl $RepoDir --depth 1
        if ($LASTEXITCODE -ne 0) {
            Write-SetupLog -Msg 'SSH clone failed; retrying over HTTPS' -Type 'WARN'
            Remove-Item -LiteralPath $RepoDir -Recurse -Force -ErrorAction SilentlyContinue
            & git clone $Script:RepoHttpsUrl $RepoDir --depth 1
            if ($LASTEXITCODE -ne 0) {
                throw "Git clone failed with exit code $LASTEXITCODE"
            }
        }
        Write-SetupLog -Msg "Repository cloned to $RepoDir"
    } else {
        Write-SetupLog -Msg "Repository already exists at $RepoDir"
    }
    return $RepoDir
}

function Copy-HomeConfigFiles {
    <#
    .SYNOPSIS
        Deploys home config files from the repository clone as symlinks.
    .DESCRIPTION
        The startup script staged in %TEMP% by the elevated relaunch takes
        precedence over the repository copy.
    .PARAMETER RepoHomeDir
        Path to the 'windows\home' directory in the
        repository clone.
    .PARAMETER RepoScriptsDir
        Path to the 'windows\scripts' directory in the repository clone. The
        'scripts\...' entries are resolved against it, not against RepoHomeDir.
    .PARAMETER RepoCommonHomeDir
        Path to the 'common\home' directory in the repository clone. Its
        '.config', '.vimrc', '.ideavimrc' and '.vim' are shared with the Linux
        side and deployed before the Windows-specific files.
    .EXAMPLE
        Copy-HomeConfigFiles -RepoHomeDir $RepoHomeDir -RepoScriptsDir $RepoScriptsDir -RepoCommonHomeDir $RepoCommonHomeDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RepoHomeDir,
        [Parameter(Mandatory)]
        [string]$RepoScriptsDir,
        [Parameter(Mandatory)]
        [string]$RepoCommonHomeDir
    )
    # Shared with the Linux side. Deployed first, so the Windows-specific
    # entries below win when both trees provide the same name.
    $CommonConfigDir = Join-Path $RepoCommonHomeDir '.config'
    if (Test-Path -LiteralPath $CommonConfigDir -PathType Container) {
        $TargetConfigDir = Join-Path $Script:BasePath '.config'
        foreach ($Item in (Get-ChildItem -LiteralPath $CommonConfigDir -Force)) {
            $Target = Join-Path $TargetConfigDir $Item.Name
            try {
                Set-SymbolicLink -Source $Item.FullName -Target $Target
            } catch {
                Write-SetupLog -Msg ('Failed to create symlink for {0} -> {1}: {2}' -f $Item.FullName, $Target, $_.Exception.Message) -Type 'WARN'
            }
        }
        Write-SetupLog -Msg "Deployed shared configuration from $CommonConfigDir"
    } else {
        Write-SetupLog -Msg "Shared configuration not found, skipping: $CommonConfigDir" -Type 'WARN'
    }

    # lf resolves its config directory through os.UserConfigDir, which is
    # %APPDATA% on Windows rather than ~/.config, so the shared lfrc reaches the
    # MSYS2 build through a link there
    $LfConfigDir = Join-Path $CommonConfigDir 'lf'
    $LfAppDataDir = Join-Path $Env:APPDATA 'lf'
    if (Test-Path -LiteralPath $LfConfigDir -PathType Container) {
        try {
            Set-SymbolicLink -Source $LfConfigDir -Target $LfAppDataDir
        } catch {
            Write-SetupLog -Msg ('Failed to create symlink for {0} -> {1}: {2}' -f $LfConfigDir, $LfAppDataDir, $_.Exception.Message) -Type 'WARN'
        }
    }

    foreach ($SharedItem in @('.vimrc', '.ideavimrc', '.vim')) {
        $SharedSource = Join-Path $RepoCommonHomeDir $SharedItem
        if (-not (Test-Path -LiteralPath $SharedSource)) { continue }
        $SharedTarget = Join-Path $Script:BasePath $SharedItem
        try {
            Set-SymbolicLink -Source $SharedSource -Target $SharedTarget
        } catch {
            Write-SetupLog -Msg ('Failed to create symlink for {0} -> {1}: {2}' -f $SharedSource, $SharedTarget, $_.Exception.Message) -Type 'WARN'
        }
    }

    $ConfigFiles = @{
        'komorebi.json' = 'komorebi.json'
        'komorebi.bar.json' = 'komorebi.bar.json'
        '.wslconfig' = '.wslconfig'
        '.config\whkdrc' = '.config\whkdrc'
        'scripts\autohotkey\loop_accept.ahk' = 'scripts\autohotkey\loop_accept.ahk'
        'scripts\autohotkey\master.ahk' = 'scripts\autohotkey\master.ahk'
        'scripts\windows-startup.ps1' = 'scripts\windows-startup.ps1'
        'scripts\open-workspace-apps.ps1' = 'scripts\open-workspace-apps.ps1'
        'scripts\komorebi-toggle-manage.ps1' = 'scripts\komorebi-toggle-manage.ps1'
        'scripts\keep_taskbar_hidden.ps1' = 'scripts\keep_taskbar_hidden.ps1'
        'workspace-apps.json' = 'workspace-apps.json'
    }
    $TempStartupScript = Join-Path $Env:TEMP 'windows-setup-startup.ps1'

    foreach ($RelativePath in $ConfigFiles.Keys) {
        # 'scripts\...' entries live in windows\scripts, beside home\
        $SourceFile = if ($RelativePath -like 'scripts\*') {
            Join-Path $RepoScriptsDir $RelativePath.Substring('scripts\'.Length)
        } else {
            Join-Path $RepoHomeDir $RelativePath
        }
        $Target = Join-Path $Script:BasePath $ConfigFiles[$RelativePath]

        New-Item -ItemType Directory -Force -Path (Split-Path $Target) | Out-Null

        if ($RelativePath -eq 'scripts\windows-startup.ps1' -and
            (Test-Path $TempStartupScript -PathType Leaf)) {
            $TargetItem = Get-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
            if ($TargetItem) {
                Remove-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
            }
            Copy-Item $TempStartupScript $Target -Force -ErrorAction SilentlyContinue
            if (Test-Path $Target -PathType Leaf) {
                Write-SetupLog -Msg "Copied startup script to $Target"
            }
        } elseif (Test-Path $SourceFile -PathType Leaf) {
            try {
                Set-SymbolicLink -Source $SourceFile -Target $Target
            } catch {
                Write-SetupLog -Msg ('Failed to create symlink for {0} -> {1}: {2}' -f $SourceFile, $Target, $_.Exception.Message) -Type 'WARN'
            }
        } else {
            Write-SetupLog -Msg "Source file not found, skipping: $SourceFile" -Type 'WARN'
        }
    }
}

function Update-ThemesSubmodule {
    <#
    .SYNOPSIS
        Moves the themes submodule to the newest commit of its remote.
    .DESCRIPTION
        The checkout follows the commit pinned by this repository, which can be
        older than the themes remote. When the submodule is a Git repository, the
        newest commit of the remote default branch is fetched at depth 1 and
        checked out detached, so theme assets come from the newest themes build.
        A failed fetch or checkout is logged as a warning and leaves the pinned
        checkout in place.
    .PARAMETER ThemesDirectory
        Path to the themes submodule checkout.
    .EXAMPLE
        Update-ThemesSubmodule -ThemesDirectory $ThemesDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory
    )
    if (-not (Test-Path (Join-Path $ThemesDirectory '.git'))) {
        return
    }
    # stderr is left on the host stream: redirecting it produces error records
    # that a caller running with $ErrorActionPreference = 'Stop' turns fatal
    & git -C $ThemesDirectory fetch --depth 1 --quiet origin HEAD | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-SetupLog -Msg 'Could not fetch the newest themes commit; using the checked-out themes' -Type 'WARN'
        return
    }
    & git -C $ThemesDirectory checkout --detach --quiet FETCH_HEAD | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-SetupLog -Msg 'Could not check out the newest themes commit; using the checked-out themes' -Type 'WARN'
        return
    }
    $ThemesCommit = & git -C $ThemesDirectory rev-parse --short HEAD
    Write-SetupLog -Msg "Themes updated to $ThemesCommit"
}

function Get-ThemesDirectory {
    <#
    .SYNOPSIS
        Returns the themes submodule directory, initialising the submodule when needed.
    .DESCRIPTION
        Theme assets live in the themes submodule (almostlight/themes). A shallow
        clone of this repository leaves the submodule empty, so it is initialised
        on demand over SSH with the URL from .gitmodules, falling back to the
        HTTPS URL when no SSH credentials are available. The submodule is then
        moved to the newest commit of its remote, so the pinned commit is not
        what gets deployed. Returns $Null when the submodule is absent, cannot be
        initialised, or holds no assets.
    .PARAMETER RepositoryPath
        Path to the root of the repository clone.
    .EXAMPLE
        $ThemesDir = Get-ThemesDirectory -RepositoryPath $RepoDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RepositoryPath
    )
    $ThemesDir = Join-Path $RepositoryPath 'common\themes'
    if ((Test-Path $ThemesDir -PathType Container) -and
        (Get-ChildItem -LiteralPath $ThemesDir -Force -ErrorAction SilentlyContinue)) {
        Update-ThemesSubmodule -ThemesDirectory $ThemesDir
        return $ThemesDir
    }
    if (-not (Test-Path (Join-Path $RepositoryPath '.gitmodules') -PathType Leaf)) {
        Write-SetupLog -Msg 'The repository clone has no themes submodule, skipping theme deployment' -Type 'WARN'
        return $Null
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-SetupLog -Msg 'Git is required to initialise the themes submodule, skipping theme deployment' -Type 'WARN'
        return $Null
    }

    # Steps run with $ErrorActionPreference = 'Stop', where 2>&1 on a native
    # command raises the stderr text as an error; keep Continue for the captures
    $PreviousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        Write-SetupLog -Msg 'Initialising the themes submodule'
        $SubmoduleOutput = & git -C $RepositoryPath submodule update --init --depth 1 -- common/themes 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-SetupLog -Msg 'SSH submodule update failed; retrying over HTTPS' -Type 'WARN'
            $SubmoduleOutput = & git -C $RepositoryPath `
                -c "submodule.themes.url=$Script:ThemesSubmoduleUrl" `
                submodule update --init --depth 1 -- common/themes 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "git submodule update for 'themes' failed with exit code $LASTEXITCODE`: $SubmoduleOutput"
            }
        }
        if ($SubmoduleOutput) {
            Write-SetupLog -Msg "Themes submodule: $SubmoduleOutput"
        }
        Update-ThemesSubmodule -ThemesDirectory $ThemesDir
    } finally {
        $ErrorActionPreference = $PreviousErrorActionPreference
    }
    if (-not (Get-ChildItem -LiteralPath $ThemesDir -Force -ErrorAction SilentlyContinue)) {
        Write-SetupLog -Msg 'The themes submodule is empty, skipping theme deployment' -Type 'WARN'
        return $Null
    }
    Write-SetupLog -Msg "Themes submodule available at $ThemesDir" -Type 'SUCCESS'
    return $ThemesDir
}

function Get-ThemeFiles {
    <#
    .SYNOPSIS
        Finds theme asset files by wildcard under the themes submodule.
    .DESCRIPTION
        Walks the themes submodule recursively and returns the files matching
        -Filter, sorted by full path so deployment order is stable. Any layout
        under the submodule works: assets are found by file name, not by a fixed
        directory structure.
    .PARAMETER ThemesDirectory
        Path to the themes submodule.
    .PARAMETER Filter
        Wildcard applied to the file name, for example '*.vim'.
    .EXAMPLE
        Get-ThemeFiles -ThemesDirectory $ThemesDir -Filter '*.vim'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory,
        [Parameter(Mandatory)]
        [string]$Filter
    )
    Get-ChildItem -LiteralPath $ThemesDirectory -Recurse -File -Filter $Filter -ErrorAction SilentlyContinue |
        Sort-Object -Property FullName
}

function Install-ThemeVimColorSchemes {
    <#
    .SYNOPSIS
        Links the theme color schemes into the vim and gvim colors directories.
    .DESCRIPTION
        Every *.vim file under the themes submodule is symlinked into
        %USERPROFILE%\.vim\colors, which MSYS2 vim reads, and into
        %USERPROFILE%\vimfiles\colors, which Windows vim reads.
    .PARAMETER ThemesDirectory
        Path to the themes submodule.
    .EXAMPLE
        Install-ThemeVimColorSchemes -ThemesDirectory $ThemesDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory
    )
    $ColorSchemes = @(Get-ThemeFiles -ThemesDirectory $ThemesDirectory -Filter '*.vim')
    if (-not $ColorSchemes) {
        Write-SetupLog -Msg 'No vim color schemes found in the themes submodule' -Type 'WARN'
        return
    }

    # '.vim' is a symlink to the dotfiles clone, so writing theme schemes there
    # would modify the repository; vim already reads the shared color schemes
    # from that directory, so only vimfiles\colors needs the theme entries.
    $VimDirectory = Join-Path $Script:BasePath '.vim'
    $VimItem = Get-Item -LiteralPath $VimDirectory -Force -ErrorAction SilentlyContinue
    $ColorsDirectories = @((Join-Path $Script:BasePath 'vimfiles\colors'))
    if ($VimItem -and $VimItem.LinkType -eq 'SymbolicLink') {
        Write-SetupLog -Msg "'.vim' links to the dotfiles clone; theme color schemes go to vimfiles\colors only"
    } else {
        $ColorsDirectories += (Join-Path $VimDirectory 'colors')
    }
    foreach ($ColorScheme in $ColorSchemes) {
        foreach ($ColorsDirectory in $ColorsDirectories) {
            Set-SymbolicLink -Source $ColorScheme.FullName -Target (Join-Path $ColorsDirectory $ColorScheme.Name)
        }
        Write-SetupLog -Msg "Linked vim color scheme $($ColorScheme.Name) into the vim and gvim colors directories"
    }
}

function Set-VSCodeColorTheme {
    <#
    .SYNOPSIS
        Selects a color theme in the VS Code user settings.
    .DESCRIPTION
        Sets workbench.colorTheme in settings.json. The file is edited as text
        because VS Code settings may contain comments; the key is added after the
        root object when it is missing.
    .PARAMETER Label
        Theme label as declared in the extension manifest.
    .PARAMETER SettingsPath
        Path to the VS Code user settings.json.
    .EXAMPLE
        Set-VSCodeColorTheme -Label 'Navy Gold Dark'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Label,
        [string]$SettingsPath = (Join-Path $Env:APPDATA 'Code\User\settings.json')
    )
    if (-not (Test-Path $SettingsPath -PathType Leaf)) {
        Write-SetupLog -Msg "VS Code settings were not found at $SettingsPath, skipping color theme selection" -Type 'WARN'
        return
    }

    $Settings = Get-Content -LiteralPath $SettingsPath -Raw
    $Pattern = '"workbench\.colorTheme"\s*:\s*"[^"]*"'
    $Replacement = '"workbench.colorTheme": "' + $Label + '"'
    if ([regex]::IsMatch($Settings, $Pattern)) {
        $Settings = [regex]::Replace($Settings, $Pattern, $Replacement.Replace('$', '$$'))
    } else {
        $RootIndex = $Settings.IndexOf('{')
        if ($RootIndex -lt 0) {
            throw "Could not locate the root object in $SettingsPath"
        }
        $Settings = $Settings.Insert($RootIndex + 1, "`n    $Replacement,")
    }
    Set-Content -LiteralPath $SettingsPath -Value $Settings.TrimEnd() -Encoding utf8
    Write-SetupLog -Msg "Set VS Code color theme to $Label"
}

function Install-ThemeVSCodeExtensions {
    <#
    .SYNOPSIS
        Installs the theme extensions from the themes submodule into VS Code.
    .DESCRIPTION
        A theme extension is any directory under the themes submodule whose name
        contains 'vscode' and that holds a package.json manifest. The directory is
        copied to %USERPROFILE%\.vscode\extensions\<publisher>.<name>-<version>,
        which is where VS Code discovers user extensions, and the dark theme
        variant is then selected through Set-VSCodeColorTheme.
    .PARAMETER ThemesDirectory
        Path to the themes submodule.
    .EXAMPLE
        Install-ThemeVSCodeExtensions -ThemesDirectory $ThemesDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory
    )
    $Manifests = @(Get-ThemeFiles -ThemesDirectory $ThemesDirectory -Filter 'package.json' |
        Where-Object { $_.Directory.Name -match '(?i)vscode' })
    if (-not $Manifests) {
        Write-SetupLog -Msg 'No VS Code theme extensions found in the themes submodule' -Type 'WARN'
        return
    }

    $ExtensionsDir = Join-Path $Script:BasePath '.vscode\extensions'
    foreach ($Manifest in $Manifests) {
        $Definition = Get-Content -LiteralPath $Manifest.FullName -Raw | ConvertFrom-Json
        foreach ($Field in 'publisher', 'name', 'version') {
            if (-not $Definition.$Field) {
                throw "VS Code theme extension manifest $($Manifest.FullName) has no '$Field' field"
            }
        }

        $ExtensionDir = Join-Path $ExtensionsDir ('{0}.{1}-{2}' -f $Definition.publisher, $Definition.name, $Definition.version)
        if (Test-Path $ExtensionDir) {
            Remove-Item -LiteralPath $ExtensionDir -Recurse -Force
        }
        Copy-Item -LiteralPath $Manifest.Directory.FullName -Destination $ExtensionDir -Recurse -Force
        Write-SetupLog -Msg "Installed VS Code theme extension to $ExtensionDir" -Type 'SUCCESS'

        $Themes = @($Definition.contributes.themes | Where-Object { $_ })
        if (-not $Themes) {
            Write-SetupLog -Msg "Extension manifest $($Manifest.FullName) contributes no themes, skipping color theme selection" -Type 'WARN'
            continue
        }
        $Preferred = @($Themes | Where-Object { $_.uiTheme -eq 'vs-dark' }) + $Themes | Select-Object -First 1
        Set-VSCodeColorTheme -Label $Preferred.label
    }
}

function Set-WindowsTerminalSchemes {
    <#
    .SYNOPSIS
        Merges color schemes into one Windows Terminal settings file.
    .DESCRIPTION
        Rebuilds the "schemes" array from its entries, replacing the ones whose
        name matches -Schemes and appending the new ones. The file is edited as
        text because Windows Terminal settings may contain comments. When
        -DefaultSchemeName is given, profiles.defaults.colorScheme is set to it.
    .PARAMETER SettingsPath
        Path to the Windows Terminal settings.json.
    .PARAMETER Schemes
        Scheme objects, each with a name and color entries.
    .PARAMETER DefaultSchemeName
        Scheme to select as the default color scheme.
    .EXAMPLE
        Set-WindowsTerminalSchemes -SettingsPath $Path -Schemes $Schemes -DefaultSchemeName 'Navy Gold Dark'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$SettingsPath,
        [Parameter(Mandatory)]
        [object[]]$Schemes,
        [string]$DefaultSchemeName
    )
    $Settings = Get-Content -LiteralPath $SettingsPath -Raw
    $NewBlocks = @($Schemes | ForEach-Object { ($_ | ConvertTo-Json -Compress -Depth 4).Trim() })
    $NewNames = @($Schemes | ForEach-Object { $_.name })

    $ListPattern = '(?s)("schemes"\s*:\s*\[)(.*?)(\])'
    $ListMatch = [regex]::Match($Settings, $ListPattern)
    if ($ListMatch.Success) {
        $KeptBlocks = @([regex]::Matches($ListMatch.Groups[2].Value, '\{[^{}]*\}') |
            ForEach-Object { ($_.Value -replace '\r?\n\s*', ' ').Trim() } |
            Where-Object {
                $Block = $_
                -not ($NewNames | Where-Object { $Block -match ('"name"\s*:\s*"' + [regex]::Escape($_) + '"') })
            })
        $Body = "`n    " + ((@($KeptBlocks) + $NewBlocks | Where-Object { $_ }) -join ",`n    ") + "`n  "
        $Settings = $Settings.Substring(0, $ListMatch.Groups[2].Index) +`
            $Body +`
            $Settings.Substring($ListMatch.Groups[2].Index + $ListMatch.Groups[2].Length)
    } else {
        $RootIndex = $Settings.IndexOf('{')
        if ($RootIndex -lt 0) {
            throw "Could not locate the root object in $SettingsPath"
        }
        $Settings = $Settings.Insert($RootIndex + 1, "`n  `"schemes`": [`n    $($NewBlocks -join ",`n    ")`n  ],")
    }

    $Settings = Set-WindowsTerminalDefaultScheme -Settings $Settings -SettingsPath $SettingsPath -Name $DefaultSchemeName
    Set-Content -LiteralPath $SettingsPath -Value $Settings.TrimEnd() -Encoding utf8
    Write-SetupLog -Msg "Merged Windows Terminal color schemes into $SettingsPath"
}

function Set-WindowsTerminalDefaultScheme {
    <#
    .SYNOPSIS
        Sets profiles.defaults.colorScheme in Windows Terminal settings text.
    .DESCRIPTION
        Returns the settings text with colorScheme set to -Name. Returns the text
        unchanged, with a warning, when profiles.defaults cannot be located or no
        name is given.
    .PARAMETER Settings
        Windows Terminal settings as text.
    .PARAMETER SettingsPath
        Path the text came from, used in log messages.
    .PARAMETER Name
        Color scheme to select.
    .EXAMPLE
        $Settings = Set-WindowsTerminalDefaultScheme -Settings $Settings -SettingsPath $Path -Name 'Navy Gold Dark'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Settings,
        [Parameter(Mandatory)]
        [string]$SettingsPath,
        [string]$Name
    )
    if (-not $Name) {
        return $Settings
    }

    $DefaultsPattern = '(?s)("profiles"\s*:\s*\{\s*"defaults"\s*:\s*\{)(.*?)(\}\s*,?\s*"list"\s*:)'
    $DefaultsMatch = [regex]::Match($Settings, $DefaultsPattern)
    if (-not $DefaultsMatch.Success) {
        Write-SetupLog -Msg "Could not locate profiles.defaults in $SettingsPath, leaving the default color scheme unchanged" -Type 'WARN'
        return $Settings
    }

    $Defaults = $DefaultsMatch.Groups[2].Value
    $ColorSchemePattern = '"colorScheme"\s*:\s*"[^"]*"'
    $Replacement = '"colorScheme": "' + $Name + '"'
    if ([regex]::IsMatch($Defaults, $ColorSchemePattern)) {
        $Defaults = [regex]::Replace($Defaults, $ColorSchemePattern, $Replacement.Replace('$', '$$'))
    } else {
        $Defaults = "`n            $Replacement," + $Defaults
    }
    return $Settings.Substring(0, $DefaultsMatch.Groups[2].Index) +`
        $Defaults +`
        $Settings.Substring($DefaultsMatch.Groups[2].Index + $DefaultsMatch.Groups[2].Length)
}

function Set-ThemeWindowsTerminalSchemes {
    <#
    .SYNOPSIS
        Adds the theme color schemes to every Windows Terminal settings file.
    .DESCRIPTION
        Reads each *terminal*.json file under the themes submodule as an array of
        color schemes and merges them into the Windows Terminal settings files.
        The first scheme whose name contains 'Dark' becomes the default color
        scheme, falling back to the first scheme in the file.
    .PARAMETER ThemesDirectory
        Path to the themes submodule.
    .EXAMPLE
        Set-ThemeWindowsTerminalSchemes -ThemesDirectory $ThemesDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory
    )
    $SchemeFiles = @(Get-ThemeFiles -ThemesDirectory $ThemesDirectory -Filter '*terminal*.json')
    if (-not $SchemeFiles) {
        Write-SetupLog -Msg 'No Windows Terminal color schemes found in the themes submodule' -Type 'WARN'
        return
    }

    $Schemes = @(foreach ($SchemeFile in $SchemeFiles) {
        Get-Content -LiteralPath $SchemeFile.FullName -Raw | ConvertFrom-Json
    }) | Where-Object { $_.name }
    if (-not $Schemes) {
        Write-SetupLog -Msg 'The Windows Terminal scheme files hold no named schemes' -Type 'WARN'
        return
    }

    $SettingsPaths = @(
        (Join-Path $Env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json'),
        (Join-Path $Env:LOCALAPPDATA 'Microsoft\Windows Terminal\settings.json')
    ) | Where-Object { Test-Path $_ -PathType Leaf }
    if (-not $SettingsPaths) {
        Write-SetupLog -Msg 'Windows Terminal settings were not found; skipping terminal color scheme configuration' -Type 'WARN'
        return
    }

    $DefaultScheme = @($Schemes | Where-Object { $_.name -match '(?i)dark' }) + @($Schemes) | Select-Object -First 1
    foreach ($SettingsPath in $SettingsPaths) {
        Set-WindowsTerminalSchemes -SettingsPath $SettingsPath -Schemes $Schemes -DefaultSchemeName $DefaultScheme.name
    }
}

function Install-Themes {
    <#
    .SYNOPSIS
        Deploys the theme assets from the themes submodule.
    .DESCRIPTION
        Finds theme assets anywhere under the themes submodule and deploys them:
        - *.vim into %USERPROFILE%\.vim\colors and %USERPROFILE%\vimfiles\colors
        - a vscode* directory holding a package.json into
          %USERPROFILE%\.vscode\extensions, selecting its dark variant
        - *terminal*.json scheme arrays into the Windows Terminal settings
        Wallpapers named default.png and default_lock.png are deployed by
        Set-DefaultWallpaper.
    .PARAMETER ThemesDirectory
        Path to the themes submodule.
    .EXAMPLE
        Install-Themes -ThemesDirectory "$RepoDir\themes"
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ThemesDirectory
    )
    Install-ThemeVimColorSchemes -ThemesDirectory $ThemesDirectory
    Install-ThemeVSCodeExtensions -ThemesDirectory $ThemesDirectory
    Set-ThemeWindowsTerminalSchemes -ThemesDirectory $ThemesDirectory
}

function Set-DefaultWallpaper {
    <#
    .SYNOPSIS
        Sets the desktop and lock screen wallpaper from the themes submodule.
    .DESCRIPTION
        Prefers default.png and default_lock.png from the themes submodule and
        falls back to the copies in the 'windows\home\.config'
        directory of the repository clone.
    .PARAMETER RepositoryPath
        Path to the 'windows\home' directory in the
        repository clone.
    .PARAMETER ThemesDirectory
        Path to the themes submodule. Wallpapers from the repository are used
        when it is omitted.
    .EXAMPLE
        Set-DefaultWallpaper -RepositoryPath $RepoHomeDir -ThemesDirectory $ThemesDir
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RepositoryPath,
        [string]$ThemesDirectory
    )
    $SourceWallpaper = $Null
    if ($ThemesDirectory) {
        $ThemeWallpaper = @(Get-ThemeFiles -ThemesDirectory $ThemesDirectory -Filter 'default.png') | Select-Object -First 1
        if ($ThemeWallpaper) {
            $SourceWallpaper = $ThemeWallpaper.FullName
        }
    }
    if (-not $SourceWallpaper) {
        $SourceWallpaper = Join-Path $RepositoryPath '.config\default.png'
    }
    if (-not (Test-Path $SourceWallpaper -PathType Leaf)) {
        throw "Wallpaper file was not found: $SourceWallpaper"
    }

    $ConfigDir = Join-Path $Script:BasePath '.config'
    New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
    $TargetWallpaper = Join-Path $ConfigDir 'default.png'
    Set-SymbolicLink -Source $SourceWallpaper -Target $TargetWallpaper
    if (-not [WindowsSetup.ConsoleNative]::SystemParametersInfo(20, 0, $TargetWallpaper, 3)) {
        $ErrorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "Could not set wallpaper. Windows error code: $ErrorCode"
    }
    Write-SetupLog -Msg "Set desktop wallpaper to $TargetWallpaper"

    $SourceLockScreen = $Null
    if ($ThemesDirectory) {
        $ThemeLockScreen = @(Get-ThemeFiles -ThemesDirectory $ThemesDirectory -Filter 'default_lock.png') | Select-Object -First 1
        if ($ThemeLockScreen) {
            $SourceLockScreen = $ThemeLockScreen.FullName
        }
    }
    if (-not $SourceLockScreen) {
        $SourceLockScreen = Join-Path $RepositoryPath '.config\default_lock.png'
    }
    if (-not (Test-Path $SourceLockScreen -PathType Leaf)) {
        Write-SetupLog -Msg "Lock screen image was not found: $SourceLockScreen, skipping lock screen configuration" -Type 'WARN'
        return
    }

    $TargetLockScreen = Join-Path $ConfigDir 'default_lock.png'
    try {
        Set-SymbolicLink -Source $SourceLockScreen -Target $TargetLockScreen
    } catch {
        Write-SetupLog -Msg "Failed to create lock screen symlink: $($_.Exception.Message)" -Type 'WARN'
    }

    try {
        $PersonalizationPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
        New-Item -Path $PersonalizationPath -Force -ErrorAction SilentlyContinue | Out-Null
        New-ItemProperty -Path $PersonalizationPath -Name 'LockScreenImagePath' -Value $TargetLockScreen -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
        New-ItemProperty -Path $PersonalizationPath -Name 'LockScreenImageUrl' -Value $TargetLockScreen -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
        New-ItemProperty -Path $PersonalizationPath -Name 'LockScreenImageStatus' -Value 1 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
        Write-SetupLog -Msg "Set lock screen image to $TargetLockScreen"
    } catch {
        Write-SetupLog -Msg "Failed to set lock screen registry values: $($_.Exception.Message)" -Type 'WARN'
    }
}

function Register-LogonScheduledTasks {
    <#
    .SYNOPSIS
        Registers the logon tasks for the startup launcher and the Komorebi watchdog.
    .DESCRIPTION
        The startup task runs the compiled launcher when it is deployed, so no
        PowerShell has to load before komorebi, whkd, and PowerToys are created.
        The script stays the fallback so a missing launcher cannot leave the
        session without a window manager.
    .PARAMETER StartupScript
        Path to the deployed scripts\windows-startup.ps1.
    .PARAMETER LauncherPath
        Path to the deployed scripts\windows-startup-launcher.exe.
    .EXAMPLE
        Register-LogonScheduledTasks -StartupScript $StartupScript
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$StartupScript,
        [string]$LauncherPath = (Join-Path $Script:BasePath 'scripts\windows-startup-launcher.exe')
    )
    $PowerShellPath = Join-Path $Env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $TaskPrincipal = New-ScheduledTaskPrincipal `
        -UserId "$Env:USERDOMAIN\$Env:USERNAME" `
        -LogonType Interactive `
        -RunLevel Highest
    $TaskTrigger = New-ScheduledTaskTrigger -AtLogOn -User "$Env:USERDOMAIN\$Env:USERNAME"

    $StartupTaskName = 'Graphical Environment Startup'
    if (Test-Path $LauncherPath -PathType Leaf) {
        $TaskAction = New-ScheduledTaskAction -Execute $LauncherPath
    } else {
        Write-SetupLog -Msg "Startup launcher not found at $LauncherPath, registering the startup script instead" -Type 'WARN'
        $TaskAction = New-ScheduledTaskAction `
            -Execute $PowerShellPath `
            -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$StartupScript`""
    }
    $TaskSettings = New-ScheduledTaskSettingsSet `
        -Priority 0 `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries
    Register-ScheduledTask `
        -TaskName $StartupTaskName `
        -Action $TaskAction `
        -Trigger $TaskTrigger `
        -Principal $TaskPrincipal `
        -Settings $TaskSettings `
        -Force | Out-Null
    Write-SetupLog -Msg 'Configured scheduled startup task'

    $WatchdogTaskName = 'Komorebi Process Watchdog'
    $WatchdogAction = New-ScheduledTaskAction `
        -Execute $PowerShellPath `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$StartupScript`" -BarWatchdog"
    $WatchdogTrigger = New-ScheduledTaskTrigger -AtLogOn -User "$Env:USERDOMAIN\$Env:USERNAME"
    $WatchdogSettings = New-ScheduledTaskSettingsSet `
        -Priority 4 `
        -RestartCount 999 `
        -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries
    Register-ScheduledTask `
        -TaskName $WatchdogTaskName `
        -Action $WatchdogAction `
        -Trigger $WatchdogTrigger `
        -Principal $TaskPrincipal `
        -Settings $WatchdogSettings `
        -Force | Out-Null
    Start-ScheduledTask -TaskName $WatchdogTaskName
    Write-SetupLog -Msg 'Configured Komorebi process watchdog task'
}

function Install-StartupLauncher {
    <#
    .SYNOPSIS
        Compiles scripts\StartupLauncher.cs into the deployed startup launcher.
    .DESCRIPTION
        The launcher is the first stage of the logon startup: it creates
        komorebi, whkd, PowerToys, the bar, and AutoHotkey already at high
        priority, then hands the rest of the logon to windows-startup.ps1.
        Compiling it here keeps the repository free of a checked-in binary; the
        executable is only rebuilt when its source is newer.
    .PARAMETER SourceFile
        Path to windows\scripts\StartupLauncher.cs in the dotfiles repository.
    .PARAMETER TargetFile
        Path of the deployed executable.
    .EXAMPLE
        Install-StartupLauncher -SourceFile (Join-Path $RepoScriptsDir 'StartupLauncher.cs')
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$SourceFile,
        [string]$TargetFile = (Join-Path $Script:BasePath 'scripts\windows-startup-launcher.exe')
    )
    if (-not (Test-Path $SourceFile -PathType Leaf)) {
        Write-SetupLog -Msg "Startup launcher source not found, skipping: $SourceFile" -Type 'WARN'
        return
    }
    if (Test-Path $TargetFile -PathType Leaf) {
        $SourceTime = (Get-Item -LiteralPath $SourceFile).LastWriteTimeUtc
        $TargetTime = (Get-Item -LiteralPath $TargetFile).LastWriteTimeUtc
        if ($TargetTime -ge $SourceTime) {
            Write-SetupLog -Msg "Startup launcher is up to date: $TargetFile"
            return
        }
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $TargetFile) | Out-Null
    # Add-Type refuses to emit a console application from this session, so the
    # framework compiler is called directly
    $Compiler = @(
        (Join-Path $Env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $Env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
    if (-not $Compiler) {
        Write-SetupLog -Msg 'C# compiler not found, skipping the startup launcher' -Type 'WARN'
        return
    }
    Remove-Item -LiteralPath $TargetFile -Force -ErrorAction SilentlyContinue
    try {
        $CompilerOutput = & $Compiler /nologo /target:exe /optimize+ "/out:$TargetFile" $SourceFile 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $TargetFile -PathType Leaf)) {
            Write-SetupLog -Msg "Could not compile the startup launcher (exit code $LASTEXITCODE): $($CompilerOutput -join ' ')" -Type 'WARN'
            return
        }
        Write-SetupLog -Msg "Compiled startup launcher to $TargetFile" -Type 'SUCCESS'
    } catch {
        Write-SetupLog -Msg "Could not compile the startup launcher: $($_.Exception.Message)" -Type 'WARN'
    }
}

function Add-StartupFolderShortcuts {
    <#
    .SYNOPSIS
        Creates .config shortcuts to the local and global Startup folders.
    .EXAMPLE
        Add-StartupFolderShortcuts
    #>
    [CmdletBinding()]
    param ()
    $Shell = New-Object -ComObject WScript.Shell
    $ConfigDir = Join-Path $Script:BasePath '.config'

    $LocalStartupShortcut = $Shell.CreateShortcut((Join-Path $ConfigDir 'startup-local.lnk'))
    $LocalStartupShortcut.TargetPath = "$Env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"
    $LocalStartupShortcut.Save()

    $GlobalStartupShortcut = $Shell.CreateShortcut((Join-Path $ConfigDir 'startup-global.lnk'))
    $GlobalStartupShortcut.TargetPath = Join-Path $Env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup'
    $GlobalStartupShortcut.Save()

    Write-SetupLog -Msg 'Created shortcuts to local and global startup folders in .config'
}

function Add-QuickAccessPin {
    <#
    .SYNOPSIS
        Pins a folder to Explorer Quick Access.
    .DESCRIPTION
        Uses the shell 'pintohome' verb, which is how Explorer itself pins a
        folder, so no jump list file has to be edited by hand. Pinning a folder
        that is already pinned is a no-op.
    .PARAMETER Path
        Folder to pin.
    .EXAMPLE
        Add-QuickAccessPin -Path (Join-Path $Script:BasePath '.config')
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )
    $ShellApplication = New-Object -ComObject Shell.Application
    $Folder = $ShellApplication.Namespace($Path)
    if (-not $Folder) {
        throw "Could not access the folder to pin to Quick Access: $Path"
    }
    $Folder.Self.InvokeVerb('pintohome')
    Write-SetupLog -Msg "Pinned $Path to Quick Access"
}

function Deploy-HomeConfiguration {
    <#
    .SYNOPSIS
        Deploys home config, themes, wallpaper, startup tasks, and Quick Access pins.
    .DESCRIPTION
        Clones the dotfiles repository when missing, symlinks the home config
        files, deploys the theme assets from the themes submodule, sets
        wallpapers, links .vimrc for VS Code, pins the home folder and .config
        to Quick Access, removes the legacy startup shortcut, and registers the
        logon scheduled tasks.
    .EXAMPLE
        Deploy-HomeConfiguration
    #>
    [CmdletBinding()]
    param ()
    $RepoDir = Get-SetupRepository
    $RepoHomeDir = Join-Path $RepoDir 'windows\home'
    $RepoScriptsDir = Join-Path $RepoDir 'windows\scripts'
    $RepoCommonHomeDir = Join-Path $RepoDir 'common\home'
    $ThemesDir = Get-ThemesDirectory -RepositoryPath $RepoDir

    Copy-HomeConfigFiles -RepoHomeDir $RepoHomeDir -RepoScriptsDir $RepoScriptsDir -RepoCommonHomeDir $RepoCommonHomeDir
    if ($ThemesDir) {
        Install-Themes -ThemesDirectory $ThemesDir
    }
    Set-DefaultWallpaper -RepositoryPath $RepoHomeDir -ThemesDirectory $ThemesDir

    $SourceVimrc = Join-Path $Script:BasePath '.vimrc'
    $TargetVimrc = Join-Path $Env:APPDATA 'Code\User\.vimrc'
    if (Test-Path $SourceVimrc) {
        Set-SymbolicLink -Source $SourceVimrc -Target $TargetVimrc
        Write-SetupLog -Msg "Created symlink from $SourceVimrc to $TargetVimrc" -Type 'SUCCESS'
    } else {
        Write-SetupLog -Msg "Source .vimrc not found at $SourceVimrc, skipping symlink" -Type 'WARN'
    }

    $StartupScript = Join-Path $Script:BasePath 'scripts\windows-startup.ps1'
    if (-not (Test-Path $StartupScript -PathType Leaf)) {
        throw "Startup script was not deployed: $StartupScript"
    }

    Add-QuickAccessPin -Path $Script:BasePath
    Add-QuickAccessPin -Path (Join-Path $Script:BasePath '.config')

    $StartupFolder = Join-Path $Env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup'
    Remove-Item (Join-Path $StartupFolder '01-startup.lnk') -Force -ErrorAction SilentlyContinue

    Install-StartupLauncher -SourceFile (Join-Path $RepoScriptsDir 'StartupLauncher.cs')
    Register-LogonScheduledTasks -StartupScript $StartupScript
    Add-StartupFolderShortcuts
}

#endregion

#region System and desktop settings

function Enable-RemoteDesktop {
    <#
    .SYNOPSIS
        Enables RDP and the Remote Desktop firewall rule group.
    .EXAMPLE
        Enable-RemoteDesktop
    #>
    [CmdletBinding()]
    param ()
    Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' `
        -Name 'fDenyTSConnections' -Value 0
    Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
}

function Add-StartupDefenderExclusions {
    <#
    .SYNOPSIS
        Excludes the logon startup programs from Defender scanning.
    .DESCRIPTION
        Real-time scanning of the komorebi, whkd, PowerToys, and AutoHotkey
        binaries and of their module loads is the largest cost left in the logon
        path once PowerShell is out of it. Exclusions are skipped when the
        Defender cmdlets are unavailable or Tamper Protection refuses them.
    .EXAMPLE
        Add-StartupDefenderExclusions
    #>
    [CmdletBinding()]
    param ()
    if (-not (Get-Command Add-MpPreference -ErrorAction SilentlyContinue)) {
        Write-SetupLog -Msg 'Defender cmdlets are unavailable, skipping startup exclusions' -Type 'WARN'
        return
    }

    $Existing = @()
    try {
        $Existing = @((Get-MpPreference -ErrorAction Stop).ExclusionPath)
    } catch {
        Write-SetupLog -Msg "Could not read Defender exclusions: $($_.Exception.Message)" -Type 'WARN'
        return
    }

    $Paths = @(
        (Join-Path ${env:ProgramFiles} 'komorebi\bin'),
        (Join-Path ${env:ProgramFiles} 'whkd\bin'),
        (Join-Path ${env:ProgramFiles} 'AutoHotkey'),
        (Join-Path $Env:LOCALAPPDATA 'PowerToys'),
        (Join-Path $Script:BasePath 'scripts')
    )
    foreach ($Path in $Paths) {
        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            Write-SetupLog -Msg "Defender exclusion skipped, path does not exist: $Path" -Type 'WARN'
            continue
        }
        if ($Existing -contains $Path) {
            continue
        }
        try {
            Add-MpPreference -ExclusionPath $Path -ErrorAction Stop
            Write-SetupLog -Msg "Excluded from Defender scanning: $Path"
        } catch {
            Write-SetupLog -Msg "Could not add the Defender exclusion for $Path`: $($_.Exception.Message)" -Type 'WARN'
        }
    }
}

function Set-DesktopUiSettings {
    <#
    .SYNOPSIS
        Applies dark theme, minimal taskbar, legacy context menu, and related UI settings.
    .DESCRIPTION
        Sets Personalize/Explorer/Accent/Input Method registry values and
        broadcasts the theme change so it applies immediately.
    .EXAMPLE
        Set-DesktopUiSettings
    #>
    [CmdletBinding()]
    param ()
    $PersonalizePath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    if (-not (Test-Path $PersonalizePath)) {
        New-Item $PersonalizePath -ErrorAction SilentlyContinue | Out-Null
    }
    Set-RegistryValue -Path $PersonalizePath -Name 'AppsUseLightTheme' -Value 0 -Type DWord
    Set-RegistryValue -Path $PersonalizePath -Name 'SystemUsesLightTheme' -Value 0 -Type DWord
    Set-RegistryValue -Path $PersonalizePath -Name 'EnableTransparency' -Value 0 -Type DWord

    # Broadcast theme change to apply dark mode immediately
    $Null = Start-Process -FilePath 'rundll32.exe' -ArgumentList 'user32.dll,UpdatePerUserSystemParameters' -WindowStyle Hidden -Wait
    $Null = Start-Process -FilePath 'rundll32.exe' -ArgumentList 'user32.dll,SendMessageTimeoutA 0xFFFF 0x001A 0 0 SMTO_ABORTIFHUNG 5000' -WindowStyle Hidden -Wait

    $AdvancedPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    if (-not (Test-Path $AdvancedPath)) {
        New-Item $AdvancedPath -ErrorAction SilentlyContinue | Out-Null
    }
    @{
        TaskbarAl = 0
        TaskbarSi = 0
        SearchboxTaskbarMode = 0
        TaskbarSearchMode = 0
        ShowTaskViewButton = 0
        ShowCopilotButton = 0
    }.GetEnumerator() | ForEach-Object {
        Set-RegistryValue -Path $AdvancedPath -Name $_.Key -Value $_.Value -Type DWord
    }

    $TaskbarDeveloperSettingsPath = Join-Path $AdvancedPath 'TaskbarDeveloperSettings'
    New-Item -Path $TaskbarDeveloperSettingsPath -Force -ErrorAction SilentlyContinue | Out-Null
    Set-RegistryValue -Path $TaskbarDeveloperSettingsPath -Name 'TaskbarEndTask' -Value 1 -Type DWord

    $LegacyContextMenuPath = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
    New-Item -Path $LegacyContextMenuPath -Force -ErrorAction SilentlyContinue | Out-Null
    Set-RegistryValue -Path $LegacyContextMenuPath -Name '(default)' -Value '' -Type String

    Set-RegistryValue -Path 'HKCU:\Control Panel\Desktop' -Name 'WindowArrangementActive' -Value 0 -Type DWord
    Set-RegistryValue -Path $AdvancedPath -Name 'EnableSnapAssist' -Value 0 -Type DWord

    # Square window corners (0 = default, 1 = do not round, 2 = round, 3 = round small)
    Set-RegistryValue -Path 'HKCU:\Software\Microsoft\Windows\DWM' -Name 'WindowCornerPreference' -Value 1 -Type DWord

    $AccentPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'
    if (-not (Test-Path $AccentPath)) {
        New-Item $AccentPath -ErrorAction SilentlyContinue | Out-Null
    }
    Set-RegistryValue -Path $AccentPath -Name 'AccentColorMenu' -Value 0xFF24AEDF -Type DWord
    Set-RegistryValue -Path $PersonalizePath -Name 'ColorPrevalence' -Value 0 -Type DWord

    $InputMethodPath = 'HKCU:\Control Panel\Input Method'
    if (-not (Test-Path $InputMethodPath)) {
        New-Item $InputMethodPath -ErrorAction SilentlyContinue | Out-Null
    }
    Set-RegistryValue -Path $InputMethodPath -Name 'ShowStatus' -Value 2 -Type DWord

    Write-SetupLog -Msg 'Configured taskbar settings, hid optional taskbar controls and input indicator, enabled End Task, restored the legacy context menu, and set square window corners'
}

function Clear-TaskbarPins {
    <#
    .SYNOPSIS
        Removes all pinned taskbar items and restarts Explorer.
    .EXAMPLE
        Clear-TaskbarPins
    #>
    [CmdletBinding()]
    param ()
    $TaskbandPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Taskband'
    $Taskband = Get-ItemProperty -Path $TaskbandPath -ErrorAction SilentlyContinue
    $HadPins = $Null -ne $Taskband
    if ($HadPins) {
        $PropertyNames = $Taskband.PSObject.Properties.Name
        $HadPins = ($PropertyNames -contains 'Favorites') -or
            ($PropertyNames -contains 'FavoritesResolve')
    }

    Remove-ItemProperty -Path $TaskbandPath -Name @('Favorites', 'FavoritesResolve') -ErrorAction SilentlyContinue
    Restart-ExplorerShell

    if ($HadPins) {
        Write-SetupLog -Msg 'Removed all pinned taskbar items and restarted Explorer'
    } else {
        Write-SetupLog -Msg 'No pinned taskbar items found; restarted Explorer to apply taskbar settings'
    }
}

function Set-PolishKeyboardLayout {
    <#
    .SYNOPSIS
        Configures pl-PL with the Polish (programmer) keyboard layout.
    .EXAMPLE
        Set-PolishKeyboardLayout
    #>
    [CmdletBinding()]
    param ()
    $Lang = New-WinUserLanguageList pl-PL
    $Lang[0].InputMethodTips.Clear()
    $Lang[0].InputMethodTips.Add('0415:00000415')
    Set-WinUserLanguageList $Lang -Force
    Write-SetupLog -Msg 'Polish language and keyboard layout configured successfully'
}

function Remove-BloatwareApps {
    <#
    .SYNOPSIS
        Removes consumer/bloat AppX packages for all users.
    .DESCRIPTION
        Also removes OneDrive from the Explorer navigation pane.
    .EXAMPLE
        Remove-BloatwareApps
    #>
    [CmdletBinding()]
    param ()
    $Apps = @(
        'Microsoft.XboxApp', 'Microsoft.XboxGamingOverlay', 'Microsoft.XboxGameOverlay',
        'Microsoft.XboxSpeechToTextOverlay', 'Microsoft.GamingApp', 'Microsoft.ZuneMusic',
        'Microsoft.ZuneVideo', 'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.GetHelp',
        'Microsoft.Getstarted', 'Microsoft.MicrosoftOfficeHub', 'Microsoft.People',
        'Microsoft.PowerAutomateDesktop', 'Microsoft.Todos', 'Microsoft.WindowsFeedbackHub',
        'MicrosoftTeams', 'Microsoft.SkypeApp'
    )

    foreach ($App in $Apps) {
        Get-AppxPackage -Name $App -AllUsers | Remove-AppxPackage -ErrorAction SilentlyContinue
    }

    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\Shell' -Name 'OneDrive' -ErrorAction SilentlyContinue
}

function Disable-TelemetryScheduledTasks {
    <#
    .SYNOPSIS
        Disables selected Windows telemetry and CEIP scheduled tasks.
    .DESCRIPTION
        Tasks are kept and can be re-enabled; only their state is changed.
    .EXAMPLE
        Disable-TelemetryScheduledTasks
    #>
    [CmdletBinding()]
    param ()
    $TasksToDisable = @(
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'Microsoft Compatibility Appraiser' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'ProgramDataUpdater' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'Consolidator' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'KernelCeipTask' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'UsbCeip' }
        @{ Path = '\Microsoft\Windows\Feedback\Siuf\'; Name = 'DmClient' }
        @{ Path = '\Microsoft\Windows\Feedback\Siuf\'; Name = 'DmClientOnScenarioDownload' }
    )

    foreach ($TaskDefinition in $TasksToDisable) {
        $Task = Get-ScheduledTask `
            -TaskPath $TaskDefinition.Path `
            -TaskName $TaskDefinition.Name `
            -ErrorAction SilentlyContinue
        if (-not $Task) {
            Write-SetupLog -Msg "Scheduled task not present, skipping: $($TaskDefinition.Path)$($TaskDefinition.Name)"
            continue
        }
        if ($Task.State -eq 'Disabled') {
            Write-SetupLog -Msg "Scheduled task already disabled: $($TaskDefinition.Path)$($TaskDefinition.Name)"
            continue
        }
        Disable-ScheduledTask `
            -TaskPath $TaskDefinition.Path `
            -TaskName $TaskDefinition.Name `
            -ErrorAction Stop | Out-Null
        Write-SetupLog -Msg "Disabled scheduled task: $($TaskDefinition.Path)$($TaskDefinition.Name)"
    }
}

#endregion
#region Autostart management

function Remove-AutostartRegistryEntries {
    <#
    .SYNOPSIS
        Removes matching Run/RunOnce entries (per-user, per-machine, 32-bit view).
    .DESCRIPTION
        Outputs the names of the removed entries so callers can also block
        them via StartupApproved.
    .PARAMETER Pattern
        Regex matching app names/command lines to remove.
    .EXAMPLE
        $Removed = @(Remove-AutostartRegistryEntries -Pattern $Pattern)
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Pattern
    )
    $RunKeyPaths = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce'
    )
    foreach ($KeyPath in $RunKeyPaths) {
        if (-not (Test-Path -Path $KeyPath)) { continue }
        $Key = Get-Item -Path $KeyPath
        foreach ($ValueName in @($Key.GetValueNames())) {
            if ([String]::IsNullOrEmpty($ValueName)) { continue }
            $ValueText = [String]$Key.GetValue($ValueName)
            if ($ValueName -match $Pattern -or $ValueText -match $Pattern) {
                try {
                    Remove-ItemProperty -Path $KeyPath -Name $ValueName -Force -ErrorAction Stop
                    Write-SetupLog -Msg "Removed autostart registry entry '$ValueName' from $KeyPath"
                    Write-Output $ValueName
                } catch {
                    Write-SetupLog -Msg "Could not remove autostart registry entry '$ValueName' from ${KeyPath}: $($_.Exception.Message)" -Type 'WARN'
                }
            }
        }
    }
}

function Disable-StartupApprovedEntries {
    <#
    .SYNOPSIS
        Marks matching StartupApproved entries as disabled (0x03).
    .DESCRIPTION
        Prevents apps from silently re-enabling their autostart entries. Also
        creates disabled (0x03) StartupApproved\Run entries for -RunValueNames,
        so apps that re-add their Run entry later (e.g. Teams) stay blocked.
    .PARAMETER Pattern
        Regex matching entry names to disable.
    .PARAMETER RunValueNames
        Run value names to block in StartupApproved\Run even when no entry
        exists yet.
    .EXAMPLE
        Disable-StartupApprovedEntries -Pattern $Pattern -RunValueNames $Removed
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Pattern,
        [string[]]$RunValueNames = @()
    )
    $StartupApprovedPaths = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'
    )
    foreach ($ApprovedPath in $StartupApprovedPaths) {
        if (-not (Test-Path -Path $ApprovedPath)) { continue }
        $ApprovedKey = Get-Item -Path $ApprovedPath
        foreach ($ValueName in @($ApprovedKey.GetValueNames())) {
            if ($ValueName -notmatch $Pattern) { continue }
            $Bytes = [byte[]]$ApprovedKey.GetValue($ValueName)
            if ($Bytes.Length -eq 0 -or $Bytes[0] -eq 0x03) { continue }
            $Bytes[0] = 0x03
            Set-ItemProperty -Path $ApprovedPath -Name $ValueName -Value $Bytes -Type Binary -Force -ErrorAction SilentlyContinue
            Write-SetupLog -Msg "Marked StartupApproved entry '$ValueName' as disabled in $ApprovedPath"
        }
    }

    # Ensure known Run value names stay disabled even if the app re-adds them
    $RunApprovedPath = $StartupApprovedPaths[0]
    if ($RunValueNames.Count -gt 0 -and (Test-Path -Path $RunApprovedPath)) {
        $ApprovedKey = Get-Item -Path $RunApprovedPath
        foreach ($ValueName in ($RunValueNames | Select-Object -Unique)) {
            if ([String]::IsNullOrEmpty($ValueName)) { continue }
            $Existing = $ApprovedKey.GetValue($ValueName, $Null)
            if ($Existing -is [byte[]] -and $Existing.Length -gt 0 -and $Existing[0] -eq 0x03) { continue }
            $Bytes = if ($Existing -is [byte[]] -and $Existing.Length -ge 12) { [byte[]]$Existing } else { [byte[]]::new(12) }
            $Bytes[0] = 0x03
            Set-ItemProperty -Path $RunApprovedPath -Name $ValueName -Value $Bytes -Type Binary -Force -ErrorAction SilentlyContinue
            Write-SetupLog -Msg "Blocked StartupApproved Run entry '$ValueName' (0x03) so it cannot be re-enabled"
        }
    }
}

function Disable-TeamsStartupTask {
    <#
    .SYNOPSIS
        Disables the new Microsoft Teams startup task (TeamsTfwStartupTask).
    .DESCRIPTION
        New Teams autostart is controlled by the per-package AppModel
        SystemAppData key 'TeamsTfwStartupTask' (State=2 means enabled).
        Setting State=0 (plus LastDisabledTime) stops Teams from launching at
        login and from re-adding its Run entry. This is the documented
        Intune remediation for MSTeams_8wekyb3d8bbwe.
    .EXAMPLE
        Disable-TeamsStartupTask
    #>
    [CmdletBinding()]
    param ()
    $BasePath = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    if (-not (Test-Path -Path $BasePath)) { return }
    $Epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Get-ChildItem -Path $BasePath -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '(?i)teams' } |
        ForEach-Object {
            $TaskKeyPath = Join-Path $_.PSPath 'TeamsTfwStartupTask'
            if (-not (Test-Path -Path $TaskKeyPath)) { return }
            $Key = Get-Item -Path $TaskKeyPath
            if ($Key.GetValue('State') -eq 0) {
                Write-SetupLog -Msg "Teams startup task already disabled: $($_.PSChildName)\TeamsTfwStartupTask"
                return
            }
            Set-ItemProperty -Path $TaskKeyPath -Name 'State' -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path $TaskKeyPath -Name 'LastDisabledTime' -Value $Epoch -Type DWord -Force -ErrorAction Stop
            Write-SetupLog -Msg "Disabled Teams startup task: $($_.PSChildName)\TeamsTfwStartupTask (State=0)"
        }
}

function Remove-StartupFolderItems {
    <#
    .SYNOPSIS
        Deletes matching items from the per-user and all-users Startup folders.
    .DESCRIPTION
        Matches both the file name and the shortcut target.
    .PARAMETER Pattern
        Regex matching app names/targets to remove.
    .EXAMPLE
        Remove-StartupFolderItems -Pattern $Pattern
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Pattern
    )
    $StartupFolders = @(
        (Join-Path $Env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'),
        (Join-Path $Env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup')
    )
    $ShortcutShell = New-Object -ComObject WScript.Shell
    foreach ($Folder in $StartupFolders) {
        if (-not (Test-Path -Path $Folder)) { continue }
        Get-ChildItem -Path $Folder -File -Force -ErrorAction SilentlyContinue |
            Where-Object {
                if ($_.Name -match $Pattern) { return $True }
                try {
                    $Target = $ShortcutShell.CreateShortcut($_.FullName).TargetPath
                    return $Target -match $Pattern
                } catch {
                    return $False
                }
            } |
            ForEach-Object {
                $Item = $_
                try {
                    Remove-Item -Path $Item.FullName -Force -ErrorAction Stop
                    Write-SetupLog -Msg "Removed startup item '$($Item.Name)' from $Folder"
                } catch {
                    Write-SetupLog -Msg "Could not remove startup item '$($Item.Name)' from ${Folder}: $($_.Exception.Message)" -Type 'WARN'
                }
            }
    }
}

function Disable-AppLogonTasks {
    <#
    .SYNOPSIS
        Disables scheduled tasks with a logon trigger that launch matching apps.
    .PARAMETER Pattern
        Regex matching task names, paths, or action command lines.
    .EXAMPLE
        Disable-AppLogonTasks -Pattern $Pattern
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Pattern
    )
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object {
            $Task = $_
            $HasLogonTrigger = @($Task.Triggers |
                Where-Object { "$($_.TriggerType)" -eq 'Logon' }).Count -gt 0
            if (-not $HasLogonTrigger) { return $False }
            $ActionText = ($Task.Actions |
                ForEach-Object { '{0} {1}' -f $_.Execute, $_.Arguments }) -join ' '
            return ($Task.TaskName -match $Pattern) -or
                ($Task.TaskPath -match $Pattern) -or
                ($ActionText -match $Pattern)
        } |
        ForEach-Object {
            if ($_.State -ne 'Disabled') {
                Disable-ScheduledTask -TaskPath $_.TaskPath -TaskName $_.TaskName -ErrorAction SilentlyContinue | Out-Null
                Write-SetupLog -Msg "Disabled logon scheduled task '$($_.TaskPath)$($_.TaskName)'"
            } else {
                Write-SetupLog -Msg "Logon scheduled task already disabled: $($_.TaskPath)$($_.TaskName)"
            }
        }
}

function Set-DiscordOpenOnStartupDisabled {
    <#
    .SYNOPSIS
        Sets OPEN_ON_STARTUP=false in Discord's settings.json.
    .DESCRIPTION
        Discord re-adds its Run entry on launch unless its own setting is off.
    .EXAMPLE
        Set-DiscordOpenOnStartupDisabled
    #>
    [CmdletBinding()]
    param ()
    $DiscordSettingsPath = Join-Path $Env:APPDATA 'Discord\settings.json'
    if (-not (Test-Path -Path $DiscordSettingsPath -PathType Leaf)) { return }
    try {
        $DiscordSettings = Get-Content -Path $DiscordSettingsPath -Raw | ConvertFrom-Json
        if ($DiscordSettings.PSObject.Properties['OPEN_ON_STARTUP']) {
            $DiscordSettings.OPEN_ON_STARTUP = $False
        } else {
            $DiscordSettings | Add-Member -MemberType NoteProperty -Name 'OPEN_ON_STARTUP' -Value $False
        }
        ($DiscordSettings | ConvertTo-Json -Depth 100) |
            Set-Content -Path $DiscordSettingsPath -Encoding utf8
        Write-SetupLog -Msg 'Set OPEN_ON_STARTUP=false in Discord settings.json'
    } catch {
        Write-SetupLog -Msg "Could not update Discord settings.json: $($_.Exception.Message)" -Type 'WARN'
    }
}

function Disable-AppAutostart {
    <#
    .SYNOPSIS
        Stops Discord, Teams, and other third-party apps from launching at login.
    .DESCRIPTION
        Removes matching Run/RunOnce registry entries, Startup folder items,
        and logon-trigger scheduled tasks; disables matching StartupApproved
        entries (creating blocks for re-added Run entries); disables the new
        Teams startup task; and turns off Discord's own open-on-startup
        setting.
    .EXAMPLE
        Disable-AppAutostart
    #>
    [CmdletBinding()]
    param ()
    $Pattern = Get-AutostartPatternRegex
    $RemovedNames = @(Remove-AutostartRegistryEntries -Pattern $Pattern)
    # Teams re-adds its Run entry on launch; block the known names permanently
    $RemovedNames += @('Teams', 'MSTeams', 'com.squirrel.Teams.Teams')
    Disable-StartupApprovedEntries -Pattern $Pattern -RunValueNames $RemovedNames
    Remove-StartupFolderItems -Pattern $Pattern
    Disable-AppLogonTasks -Pattern $Pattern
    Disable-TeamsStartupTask
    Set-DiscordOpenOnStartupDisabled
    Write-SetupLog -Msg 'Disabled autostart for Discord, Teams, and other third-party apps'
}

function Enable-OpenVpnAutostart {
    <#
    .SYNOPSIS
        Starts OpenVPN GUI at logon and reconnects the VPN by default.
    .DESCRIPTION
        Adds a per-user Run entry for openvpn-gui.exe with --connect pointing
        at the first available .ovpn profile, so the GUI connects (and, on
        GUI 11.34+, reconnects previously active connections) when it starts.
        The entry is marked enabled in StartupApproved so Windows does not
        list it as disabled. Runs only when the full installation option was
        selected; 'OpenVPN' is also excluded from the autostart-strip pattern
        in that case. Requires OpenVPN to be installed.
    .PARAMETER Install
        Whether the full installation option was selected.
    .EXAMPLE
        Enable-OpenVpnAutostart -Install
    #>
    [CmdletBinding()]
    param (
        [switch]$Install
    )
    if (-not $Install) {
        Write-SetupLog -Msg 'Skipping OpenVPN autostart configuration (full installation not selected)'
        return
    }

    $OpenVpnRoot = $Null
    foreach ($KeyPath in @('HKLM:\SOFTWARE\OpenVPN', 'HKLM:\SOFTWARE\WOW6432Node\OpenVPN')) {
        $RootValue = (Get-Item -Path $KeyPath -ErrorAction SilentlyContinue).GetValue('')
        if ($RootValue) {
            $OpenVpnRoot = $RootValue
            break
        }
    }
    if (-not $OpenVpnRoot) {
        $OpenVpnRoot = Join-Path ${Env:ProgramFiles} 'OpenVPN'
    }
    $GuiExe = Join-Path $OpenVpnRoot 'bin\openvpn-gui.exe'
    if (-not (Test-Path $GuiExe -PathType Leaf)) {
        Write-SetupLog -Msg "OpenVPN GUI not found at $GuiExe, skipping OpenVPN autostart configuration" -Type 'WARN'
        return
    }

    # Auto-connect the first profile found; the GUI reconnects it on start
    $ProfileDirs = @(
        (Join-Path $Env:USERPROFILE 'OpenVPN\config'),
        (Join-Path $OpenVpnRoot 'config')
    )
    $Profile = $Null
    foreach ($ProfileDir in $ProfileDirs) {
        if (Test-Path $ProfileDir -PathType Container) {
            $Profile = Get-ChildItem -Path $ProfileDir -File -Filter '*.ovpn' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($Profile) { break }
        }
    }

    $Command = "`"$GuiExe`""
    if ($Profile) {
        $Command += " --connect `"$($Profile.FullName)`""
    }

    $RunPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    New-ItemProperty -Path $RunPath -Name 'OpenVPN GUI' -Value $Command -PropertyType String -Force | Out-Null
    Write-SetupLog -Msg "Added autostart entry 'OpenVPN GUI' = $Command"

    # Mark the entry as enabled (0x02) so Windows does not list it as disabled
    $ApprovedPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
    if (Test-Path -Path $ApprovedPath) {
        $Bytes = [byte[]]::new(12)
        $Bytes[0] = 0x02
        Set-ItemProperty -Path $ApprovedPath -Name 'OpenVPN GUI' -Value $Bytes -Type Binary -Force -ErrorAction SilentlyContinue
        Write-SetupLog -Msg "Marked StartupApproved entry 'OpenVPN GUI' as enabled"
    }
}

#endregion

#region Startup and verification

function Invoke-StartupAndRestartExplorer {
    <#
    .SYNOPSIS
        Runs the deployed startup script and restarts Explorer hidden.
    .EXAMPLE
        Invoke-StartupAndRestartExplorer
    #>
    [CmdletBinding()]
    param ()
    & (Join-Path $Script:BasePath 'scripts\windows-startup.ps1')
    Restart-ExplorerShell
    Write-SetupLog -Msg 'Restarted Explorer shell without opening an Explorer window'
}

function Invoke-FinalVerification {
    <#
    .SYNOPSIS
        Runs all post-setup verification checks and logs PASS/FAIL.
    .DESCRIPTION
        Any failed check marks $Script:HadErrors so the script exits with
        code 1. In WhatIf mode only a WHATIF line is logged.
    .EXAMPLE
        Invoke-FinalVerification
    #>
    [CmdletBinding()]
    param ()
    Write-Phase -Name 'Verification'
    if ($Script:WhatIf) {
        Write-SetupLog -Msg 'Would verify registry, language, startup, autostart, and scheduled-task settings' -Type 'WHATIF'
        return
    }

    $Pattern = Get-AutostartPatternRegex
    $Checks = @(
        @{
            Name = 'Input method indicator hidden'
            Test = {
                try {
                    $ShowStatus = Get-ItemPropertyValue 'HKCU:\Control Panel\Input Method' -Name 'ShowStatus' -ErrorAction Stop
                    return $ShowStatus -eq 2
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Taskbar controls hidden'
            Test = {
                try {
                    $Advanced = Get-ItemProperty `
                        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' `
                        -ErrorAction Stop
                    return ($Advanced.SearchboxTaskbarMode -eq 0) -and
                        ($Advanced.TaskbarSearchMode -eq 0) -and
                        ($Advanced.ShowTaskViewButton -eq 0) -and
                        ($Advanced.ShowCopilotButton -eq 0)
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Square window corners'
            Test = {
                try {
                    $Corners = Get-ItemPropertyValue 'HKCU:\Software\Microsoft\Windows\DWM' -Name 'WindowCornerPreference' -ErrorAction Stop
                    return $Corners -eq 1
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Polish keyboard layout configured'
            Test = {
                try {
                    # Windows may report the tag as 'pl' instead of 'pl-PL'
                    $Polish = Get-WinUserLanguageList |
                        Where-Object { $_.LanguageTag -match '(?i)^pl(-PL)?$' } |
                        Select-Object -First 1
                    if ($Polish -eq $Null) { return $False }
                    return $Polish.InputMethodTips -contains '0415:00000415'
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Startup script deployed'
            Test = {
                Test-Path (Join-Path $Script:BasePath 'scripts\windows-startup.ps1') -PathType Leaf
            }
        }
        @{
            Name = 'Graphical startup task registered'
            Test = {
                $Null -ne (Get-ScheduledTask -TaskName 'Graphical Environment Startup' -ErrorAction Stop)
            }
        }
        @{
            Name = 'Startup launcher compiled'
            Test = {
                Test-Path (Join-Path $Script:BasePath 'scripts\windows-startup-launcher.exe') -PathType Leaf
            }
        }
        @{
            Name = 'Graphical startup task runs the launcher'
            Test = {
                try {
                    $Action = (Get-ScheduledTask -TaskName 'Graphical Environment Startup' -ErrorAction Stop).Actions[0]
                    return $Action.Execute -like '*windows-startup-launcher.exe'
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Komorebi watchdog task registered'
            Test = {
                $Null -ne (Get-ScheduledTask -TaskName 'Komorebi Process Watchdog' -ErrorAction Stop)
            }
        }
        @{
            Name = 'Hyper-V enabled'
            Test = {
                try {
                    $State = Get-WindowsFeatureState -FeatureName 'Microsoft-Hyper-V'
                    return $State -match '(?i)^(Enabled|Enable Pending)'
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'Teams startup task disabled'
            Test = {
                try {
                    $Base = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
                    if (-not (Test-Path -Path $Base)) { return $True }
                    $Enabled = Get-ChildItem -Path $Base -Force -ErrorAction SilentlyContinue |
                        Where-Object { $_.PSChildName -match '(?i)teams' } |
                        ForEach-Object { Join-Path $_.PSPath 'TeamsTfwStartupTask' } |
                        Where-Object { Test-Path -Path $_ } |
                        ForEach-Object { (Get-Item -Path $_).GetValue('State') } |
                        Where-Object { $_ -ne 0 }
                    return @($Enabled).Count -eq 0
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'No third-party autostart entries remain'
            Test = {
                try {
                    $CheckRunKeyPaths = @(
                        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
                        'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
                        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
                        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
                    )
                    foreach ($KeyPath in $CheckRunKeyPaths) {
                        if (-not (Test-Path -Path $KeyPath)) { continue }
                        $Key = Get-Item -Path $KeyPath
                        foreach ($ValueName in @($Key.GetValueNames())) {
                            if ([String]::IsNullOrEmpty($ValueName)) { continue }
                            $ValueText = [String]$Key.GetValue($ValueName)
                            if ($ValueName -match $Pattern -or $ValueText -match $Pattern) {
                                return $False
                            }
                        }
                    }
                    $CheckStartupFolders = @(
                        (Join-Path $Env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'),
                        (Join-Path $Env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup')
                    )
                    foreach ($Folder in $CheckStartupFolders) {
                        if (-not (Test-Path -Path $Folder)) { continue }
                        $Hit = Get-ChildItem -Path $Folder -File -Force -ErrorAction SilentlyContinue |
                            Where-Object { $_.Name -match $Pattern }
                        if ($Hit) { return $False }
                    }
                    return $True
                } catch {
                    return $False
                }
            }
        }
        @{
            Name = 'OpenVPN autostart entry present (full installation only)'
            Test = {
                if (-not $Script:InstallAllRecommendedPackages) { return $True }
                try {
                    $Value = Get-ItemPropertyValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OpenVPN GUI' -ErrorAction Stop
                    return -not [String]::IsNullOrEmpty($Value)
                } catch {
                    return $False
                }
            }
        }
    )

    $FailedChecks = [System.Collections.Generic.List[string]]::new()
    foreach ($Check in $Checks) {
        Assert-SetupCheck -Name $Check.Name -Test $Check.Test -FailedChecks ([ref]$FailedChecks)
    }

    if ($FailedChecks.Count -gt 0) {
        $Script:HadErrors = $True
        Write-SetupLog -Msg "Verification failed for $($FailedChecks.Count) check(s)" -Type 'ERROR'
    } else {
        Write-SetupLog -Msg 'Verification passed for all checks' -Type 'SUCCESS'
    }
}

#endregion

#region Background steps

function Start-SetupStepInBackground {
    <#
    .SYNOPSIS
        Starts one setup step in a second PowerShell window.
    .DESCRIPTION
        Relaunches this script with -RunStep so the child process executes only
        the requested step and logs to setup.<runid>.<step>.log. The child
        inherits elevation from the already-elevated parent, so no UAC prompt
        appears. Returns the started Process object.
    .PARAMETER Step
        Step name to run in the background, e.g. 'debloat' or 'packages'.
    .PARAMETER AllRecommended
        Forwarded to the child so the packages/system-features steps install
        the full recommended set.
    .PARAMETER FedoraWSL
        Forwarded to the child so the system-features step also installs
        Fedora on WSL.
    .EXAMPLE
        $Proc = Start-SetupStepInBackground -Step 'debloat'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Step,
        [switch]$AllRecommended,
        [switch]$FedoraWSL
    )
    $Shell = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $Shell) {
        $Shell = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    }
    if (-not $Shell) {
        throw 'Could not find PowerShell to run the background step.'
    }
    $Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -RunStep $Step"
    if ($AllRecommended) {
        $Arguments += ' -AllRecommended'
    }
    if ($FedoraWSL) {
        $Arguments += ' -FedoraWSL'
    }
    Write-SetupLog -Msg "Starting background step '$Step' in a second terminal (pid will follow)"
    return Start-Process -FilePath $Shell -ArgumentList $Arguments -PassThru
}

function Test-RequiredPackagesInstalled {
    <#
    .SYNOPSIS
        Checks whether the programs required by later setup steps are installed.
    .DESCRIPTION
        Verifies each strictly necessary winget package (MSYS2, PowerToys,
        komorebi, whkd, AutoHotkey, PowerShell) is present via winget list, so
        the main flow can skip blocking on the background packages window when
        everything the remaining steps need is already available.
    .EXAMPLE
        if (Test-RequiredPackagesInstalled) { ... }
    #>
    [CmdletBinding()]
    param ()
    $Required = @(
        'MSYS2.MSYS2'
        'Microsoft.PowerToys'
        'LGUG2Z.komorebi'
        'LGUG2Z.whkd'
        'AutoHotkey.AutoHotkey'
        'Microsoft.PowerShell'
    )
    # One winget list call for all IDs instead of one call per package
    $Output = winget list --accept-source-agreements --disable-interactivity 2>$Null | Out-String
    if ($LASTEXITCODE -ne 0) {
        Write-SetupLog -Msg "winget list failed with exit code $LASTEXITCODE, assuming required programs are missing" -Type 'WARN'
        return $False
    }
    $Missing = @($Required | Where-Object { $Output -notmatch [Regex]::Escape($_) })
    if ($Missing.Count -gt 0) {
        Write-SetupLog -Msg ("Required programs not installed yet: {0}" -f ($Missing -join ', '))
        return $False
    }
    Write-SetupLog -Msg 'All programs required by the remaining steps are already installed' -Type 'SUCCESS'
    return $True
}

function Wait-SetupBackgroundStep {
    <#
    .SYNOPSIS
        Waits for a background setup step process and fails on non-zero exit.
    .DESCRIPTION
        Blocks until the process exits, then throws when the exit code is
        non-zero so Invoke-Step records the failure in $Script:HadErrors. The
        wait is bounded: a step whose window sits at a confirmation prompt would
        otherwise block the run forever, so it gives up after -TimeoutMinutes and
        fails the step instead. The window is left open for inspection.
    .PARAMETER Process
        Process returned by Start-SetupStepInBackground.
    .PARAMETER Step
        Step name, used in log messages.
    .PARAMETER TimeoutMinutes
        Give up after this many minutes. Defaults to 60.
    .PARAMETER PollSeconds
        How often to re-check the process. Defaults to 30.
    .EXAMPLE
        Wait-SetupBackgroundStep -Process $Proc -Step 'debloat'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [System.Diagnostics.Process]$Process,
        [Parameter(Mandatory)]
        [string]$Step,
        [int]$TimeoutMinutes = 60,
        [int]$PollSeconds = 30
    )
    Write-SetupLog -Msg "Waiting for background step '$Step' (pid $($Process.Id)) to finish..."
    $Deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $ElapsedSeconds = 0
    while (-not $Process.WaitForExit($PollSeconds * 1000)) {
        $ElapsedSeconds += $PollSeconds
        if ((Get-Date) -ge $Deadline) {
            Write-SetupLog -Msg "Background step '$Step' (pid $($Process.Id)) is still running after $TimeoutMinutes minute(s) - it is most likely waiting for input in its window. Leaving the window open and failing the step." -Type 'ERROR'
            throw "Background step '$Step' timed out after $TimeoutMinutes minute(s); see $Script:ScriptsPath"
        }
        if ($ElapsedSeconds % 300 -eq 0) {
            Write-SetupLog -Msg "Still waiting for background step '$Step' (pid $($Process.Id)) after $($ElapsedSeconds / 60) minute(s)..."
        }
    }
    $Process.WaitForExit()
    if ($Process.ExitCode -ne 0) {
        throw "Background step '$Step' failed with exit code $($Process.ExitCode); see its log in $Script:ScriptsPath"
    }
    Write-SetupLog -Msg "Background step '$Step' completed successfully" -Type 'SUCCESS'
}

#endregion

#region Main

try {
    $Script:BasePath = [Environment]::GetFolderPath('UserProfile')
    $Script:Downloads = Join-Path $Script:BasePath 'Downloads'
    $Script:ScriptsPath = Join-Path $Script:BasePath 'scripts'
    $Script:LogPath = Join-Path $Script:ScriptsPath "setup.$Script:SetupRunId$(if ($RunStep) { ".$RunStep" }).log"

    if ($WhatIf) {
        Write-SetupLog -Msg 'Provisioning started' -Type 'WHATIF'
    } else {
        New-Item -ItemType Directory -Force -Path $Script:Downloads, $Script:ScriptsPath, $Script:WorkPath | Out-Null
        Set-Content -Path $Script:LogPath -Value "Provisioning started: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    }

    Write-SetupLog -Msg 'Starting provisioning'

    if ($RunStep) {
        Write-SetupLog -Msg "Running single background step: $RunStep"
        switch ($RunStep) {
            'debloat' {
                Invoke-Step -Name 'debloat' -ScriptBlock { Remove-BloatwareApps }
                Invoke-Step -Name 'scheduled-task-debloat' -ScriptBlock { Disable-TelemetryScheduledTasks }
            }
            'packages' { Invoke-Step -Name 'packages' -ScriptBlock { Install-Packages -AllRecommended:$AllRecommended } }
            'msys2' { Invoke-Step -Name 'msys2-setup' -ScriptBlock { Invoke-Msys2Setup } }
            'system-features' {
                Invoke-Step -Name 'fonts' -ScriptBlock { Install-Fonts }
                Invoke-Step -Name 'hyper-v' -ScriptBlock { Enable-HyperV }
                Invoke-Step -Name 'wireless-display-and-xps-viewer' -ScriptBlock { Enable-OptionalWindowsFeatures -Install:$AllRecommended }
                if ($FedoraWSL) {
                    Invoke-Step -Name 'fedora-wsl' -ScriptBlock { Install-FedoraWsl -Install }
                }
            }
            default { throw "Unknown -RunStep '$RunStep'" }
        }
        exit $(if ($Script:HadErrors) { 1 } else { 0 })
    }

    Write-SetupLog -Msg 'Collecting user preferences...'
    $InstallAllRecommendedPackages = Read-YesNoChoice -Prompt 'Install all recommended packages? [y/N] (Choosing N installs only strictly necessary packages)'
    $InstallFedoraWSL = Read-YesNoChoice -Prompt 'Install the latest Fedora on WSL? [y/N]'
    if ($InstallAllRecommendedPackages) {
        # Full installation keeps OpenVPN autostart instead of stripping it
        $Script:AutostartAppPatterns = @($Script:AutostartAppPatterns | Where-Object { $_ -ne 'OpenVPN' })
        Write-SetupLog -Msg 'Full installation selected: OpenVPN will autostart and reconnect at logon'
    }
    Write-SetupLog -Msg 'User preferences collected. Starting provisioning...'

    Write-Phase -Name 'Package manager'
    Invoke-Step -Name 'winget' -ScriptBlock { Install-WingetCli }

    # Independent step groups run in their own PowerShell windows in parallel:
    # packages, debloat, and system features (fonts, Hyper-V, optional Windows
    # features, optional Fedora WSL). The main flow continues with the
    # package-dependent steps and waits for the windows before verification.
    $PackagesProcess = $Null
    $DebloatProcess = $Null
    $FeaturesProcess = $Null
    if ($WhatIf) {
        Write-SetupLog -Msg 'WHATIF: would start the packages, debloat and system-features steps in second terminals in parallel' -Type 'WHATIF'
    } elseif ($PSCommandPath -and (Test-Path $PSCommandPath -PathType Leaf)) {
        $PackagesProcess = Start-SetupStepInBackground -Step 'packages' -AllRecommended:$InstallAllRecommendedPackages
        $DebloatProcess = Start-SetupStepInBackground -Step 'debloat'
        $FeaturesProcess = Start-SetupStepInBackground -Step 'system-features' -AllRecommended:$InstallAllRecommendedPackages -FedoraWSL:$InstallFedoraWSL
    } else {
        Write-SetupLog -Msg 'No script file to relaunch for the background steps, will run them inline' -Type 'WARN'
    }

    # Wait for the packages window only when a program the remaining steps need
    # is still missing; otherwise keep going and wait before final verification
    if ($PackagesProcess) {
        if (Test-RequiredPackagesInstalled) {
            Write-SetupLog -Msg 'RUN: packages (background window) - required programs already available, continuing without blocking; will wait before final verification' -Type 'INFO'
        } else {
            Invoke-Step -Name 'packages' -ScriptBlock { Wait-SetupBackgroundStep -Process $PackagesProcess -Step 'packages' }
        }
    } else {
        Invoke-Step -Name 'packages' -ScriptBlock { Install-Packages -AllRecommended:$InstallAllRecommendedPackages }
    }

    Write-Phase -Name 'Development environment and dotfiles'
    # MSYS2 also gets its own window so the long pacman and toolchain run stays
    # visible. It is waited for right away: the steps that follow expect the
    # developer environment to exist, and it needs MSYS2 from the packages step.
    $Msys2Process = $Null
    if ($WhatIf) {
        Write-SetupLog -Msg 'WHATIF: would start the msys2 step in a second terminal and wait for it' -Type 'WHATIF'
    } elseif ($PSCommandPath -and (Test-Path $PSCommandPath -PathType Leaf)) {
        $Msys2Process = Start-SetupStepInBackground -Step 'msys2'
    }
    if ($Msys2Process) {
        Invoke-Step -Name 'msys2-setup' -ScriptBlock { Wait-SetupBackgroundStep -Process $Msys2Process -Step 'msys2' }
    } else {
        Invoke-Step -Name 'msys2-setup' -ScriptBlock { Invoke-Msys2Setup }
    }
    Invoke-Step -Name 'dotfiles-vimrc' -ScriptBlock { Install-Vimrc }

    Write-Phase -Name 'Home configuration and startup'
    Invoke-Step -Name 'home-config-and-startup' -ScriptBlock { Deploy-HomeConfiguration }

    Write-Phase -Name 'PowerToys configuration'
    Invoke-Step -Name 'powertoys' -ScriptBlock { Set-PowerToysConfiguration }

    Write-Phase -Name 'System and desktop settings'
    Invoke-Step -Name 'rdp' -ScriptBlock { Enable-RemoteDesktop }
    Invoke-Step -Name 'defender-exclusions' -ScriptBlock { Add-StartupDefenderExclusions }
    Invoke-Step -Name 'ui-and-komorebi-hotkeys' -ScriptBlock { Set-DesktopUiSettings }
    Invoke-Step -Name 'unpin-taskbar' -ScriptBlock { Clear-TaskbarPins }
    Invoke-Step -Name 'keyboard' -ScriptBlock { Set-PolishKeyboardLayout }
    Invoke-Step -Name 'disable-app-autostart' -ScriptBlock { Disable-AppAutostart }
    Invoke-Step -Name 'openvpn-autostart' -ScriptBlock { Enable-OpenVpnAutostart -Install:$InstallAllRecommendedPackages }

    if (-not $FeaturesProcess) {
        Write-Phase -Name 'Fonts, virtualization and optional features'
        Invoke-Step -Name 'fonts' -ScriptBlock { Install-Fonts }
        Invoke-Step -Name 'hyper-v' -ScriptBlock { Enable-HyperV }
        Invoke-Step -Name 'wireless-display-and-xps-viewer' -ScriptBlock { Enable-OptionalWindowsFeatures -Install:$InstallAllRecommendedPackages }
        Invoke-Step -Name 'fedora-wsl' -ScriptBlock { Install-FedoraWsl -Install:$InstallFedoraWSL }
    }

    if ($DebloatProcess) {
        Invoke-Step -Name 'debloat' -ScriptBlock { Wait-SetupBackgroundStep -Process $DebloatProcess -Step 'debloat' }
    } else {
        Invoke-Step -Name 'debloat' -ScriptBlock { Remove-BloatwareApps }
        Invoke-Step -Name 'scheduled-task-debloat' -ScriptBlock { Disable-TelemetryScheduledTasks }
    }

    Invoke-Step -Name 'startup-and-restart-explorer' -ScriptBlock { Invoke-StartupAndRestartExplorer }

    # Wait for the background windows so verification sees a finished state
    if ($FeaturesProcess) {
        Invoke-Step -Name 'system-features' -ScriptBlock { Wait-SetupBackgroundStep -Process $FeaturesProcess -Step 'system-features' }
    }
    if ($PackagesProcess -and -not $PackagesProcess.HasExited) {
        Invoke-Step -Name 'packages-finish' -ScriptBlock { Wait-SetupBackgroundStep -Process $PackagesProcess -Step 'packages' }
    }

    Invoke-FinalVerification

    Write-SetupLog -Msg 'Provisioning complete'
} catch {
    $Script:HadErrors = $True
    Write-SetupLog -Msg "ERROR: $_" -Type 'ERROR'
} finally {
    if (Test-Path $Script:WorkPath) {
        Remove-Item $Script:WorkPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if (-not $WhatIf) {
    # The window closes as soon as this script exits, so the outcome has to be
    # written into the log as well as printed
    $Outcome = if ($Script:HadErrors) { 'FAILURE' } else { 'SUCCESS' }
    Write-SetupLog -Msg "Setup finished: $Outcome (exit code $(if ($Script:HadErrors) { 1 } else { 0 }))" -Type $(if ($Script:HadErrors) { 'ERROR' } else { 'SUCCESS' }) -WhatIf:$False
    Write-Host "Setup log: $Script:LogPath"
    if (-not (Open-SetupLog -Path $Script:LogPath)) {
        Write-Host "Could not open the log automatically; it is at $Script:LogPath"
    }
    exit $(if ($Script:HadErrors) { 1 } else { 0 })
}

#endregion
