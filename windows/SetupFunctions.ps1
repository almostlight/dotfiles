<#
.SYNOPSIS
    Shared functions for the AlmostLight Windows setup scripts.

.DESCRIPTION
    Dot-source this file at the top of a setup script to get logging, timed
    console prompts, step execution with error capture, downloads, GitHub
    helpers, and small registry/shell helpers.

    Functions that accept -LogPath and -WhatIf default to the dot-sourcing
    script's $Script:LogPath and $Script:WhatIf variables, so a script only
    needs to set those two variables once.

.NOTES
    File Name: SetupFunctions.ps1
    Author: AlmostLight
    License: As-is
#>

# P/Invoke helpers for console input handling and wallpaper changes
if (-not ('WindowsSetup.ConsoleNative' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

namespace WindowsSetup {
    public static class ConsoleNative {
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetStdHandle(int handle);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetConsoleMode(IntPtr handle, out uint mode);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool SetConsoleMode(IntPtr handle, uint mode);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool SystemParametersInfo(
            uint action,
            uint parameter,
            string value,
            uint winIni);
    }
}
'@
}

# P/Invoke helper for walking the raw environment block of this process
if (-not ('WindowsSetup.EnvironmentNative' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

namespace WindowsSetup {
    public static class EnvironmentNative {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr GetEnvironmentStringsW();
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool FreeEnvironmentStringsW(IntPtr block);
    }
}
'@
}

#region Logging and flow control

function Write-SetupLog {
    <#
    .SYNOPSIS
        Writes a timestamped, leveled message to the console and the setup log.
    .DESCRIPTION
        Uses Write-Host for user-facing output and appends to -LogPath unless
        -WhatIf is set. Defaults to $Script:LogPath / $Script:WhatIf.
    .PARAMETER Msg
        The message to log.
    .PARAMETER Type
        Severity level: INFO, WARN, ERROR, SUCCESS, or WHATIF.
    .PARAMETER LogPath
        Log file path. Defaults to $Script:LogPath.
    .PARAMETER WhatIf
        When set, skips writing to the log file. Defaults to $Script:WhatIf.
    .EXAMPLE
        Write-SetupLog -Msg 'Done' -Type 'SUCCESS'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Msg,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'WHATIF')]
        [string]$Type = 'INFO',
        [string]$LogPath = $Script:LogPath,
        [switch]$WhatIf = $Script:WhatIf
    )
    $Line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')][$Type] $Msg"
    Write-Host $Line
    if (-not $WhatIf -and $LogPath) {
        $LogDir = Split-Path $LogPath -Parent
        if ($LogDir -and (Test-Path $LogDir -PathType Container)) {
            Add-Content -Path $LogPath -Value $Line
        }
    }
}

function Write-Phase {
    <#
    .SYNOPSIS
        Logs the start of a setup phase.
    .DESCRIPTION
        Writes a PHASE line through Write-SetupLog.
    .PARAMETER Name
        Phase name.
    .PARAMETER LogPath
        Log file path. Defaults to $Script:LogPath.
    .EXAMPLE
        Write-Phase -Name 'Package manager and fonts'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Name,
        [string]$LogPath = $Script:LogPath
    )
    Write-SetupLog -Msg "PHASE: $Name" -Type 'INFO' -LogPath $LogPath
}

function Invoke-Step {
    <#
    .SYNOPSIS
        Runs one named setup step with error capture.
    .DESCRIPTION
        Logs RUN/WHATIF/FAILED around the script block. The block runs with
        $ErrorActionPreference = 'Stop'; failures are logged and set
        $HadErrors (or $Script:HadErrors when no ref is passed) instead of
        aborting the whole setup. In WhatIf mode the block is not executed.
    .PARAMETER Name
        Step name used in log lines.
    .PARAMETER ScriptBlock
        The step body.
    .PARAMETER LogPath
        Log file path. Defaults to $Script:LogPath.
    .PARAMETER WhatIf
        When set, only logs what would run. Defaults to $Script:WhatIf.
    .PARAMETER HadErrors
        Optional ref to a boolean flag set to $True on failure.
    .EXAMPLE
        Invoke-Step -Name 'winget' -ScriptBlock { Install-WingetCli }
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Name,
        [Parameter(Mandatory)]
        [ScriptBlock]$ScriptBlock,
        [string]$LogPath = $Script:LogPath,
        [switch]$WhatIf = $Script:WhatIf,
        [ref]$HadErrors
    )
    Write-SetupLog -Msg "RUN: $Name" -Type 'INFO' -LogPath $LogPath -WhatIf:$WhatIf
    if ($WhatIf) {
        Write-SetupLog -Msg "Would run $Name" -Type 'WHATIF' -LogPath $LogPath -WhatIf:$False
        return
    }
    $PreviousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Stop'
        & $ScriptBlock
    } catch {
        Write-SetupLog -Msg "FAILED: $Name - $_" -Type 'ERROR' -LogPath $LogPath -WhatIf:$False
        if ($HadErrors) {
            $HadErrors.Value = $True
        } else {
            $Script:HadErrors = $True
        }
    } finally {
        $ErrorActionPreference = $PreviousErrorActionPreference
    }
}

function Assert-SetupCheck {
    <#
    .SYNOPSIS
        Runs one verification check and records failures.
    .DESCRIPTION
        Executes the test script block, logs PASS/FAIL, and appends the check
        name to the -FailedChecks list on failure.
    .PARAMETER Name
        Check name used in log lines.
    .PARAMETER Test
        Script block returning $True when the check passes.
    .PARAMETER FailedChecks
        Ref to a [System.Collections.Generic.List[string]] of failed checks.
    .PARAMETER LogPath
        Log file path. Defaults to $Script:LogPath.
    .PARAMETER WhatIf
        Passed through to Write-SetupLog. Defaults to $Script:WhatIf.
    .EXAMPLE
        Assert-SetupCheck -Name 'RDP enabled' -Test { ... } -FailedChecks ([ref]$Failed)
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Name,
        [Parameter(Mandatory)]
        [ScriptBlock]$Test,
        [Parameter(Mandatory)]
        [ref]$FailedChecks,
        [string]$LogPath = $Script:LogPath,
        [switch]$WhatIf = $Script:WhatIf
    )
    try {
        if (& $Test) {
            Write-SetupLog -Msg "PASS: $Name" -Type 'SUCCESS' -LogPath $LogPath -WhatIf:$WhatIf
        } else {
            Write-SetupLog -Msg "FAIL: $Name" -Type 'ERROR' -LogPath $LogPath -WhatIf:$WhatIf
            $FailedChecks.Value.Add($Name) | Out-Null
        }
    } catch {
        Write-SetupLog -Msg "FAIL: $Name - $($_.Exception.Message)" -Type 'ERROR' -LogPath $LogPath -WhatIf:$WhatIf
        $FailedChecks.Value.Add($Name) | Out-Null
    }
}

function Read-TimedChoice {
    <#
    .SYNOPSIS
        Prompts for a single-character answer with a countdown timeout.
    .DESCRIPTION
        Returns -Default on timeout, on Enter, or when console input is
        redirected (e.g. piped execution).
    .PARAMETER Prompt
        Prompt text shown with the remaining seconds.
    .PARAMETER Default
        Value returned on timeout or Enter.
    .PARAMETER TimeoutSeconds
        Countdown length in seconds.
    .EXAMPLE
        $Answer = Read-TimedChoice -Prompt 'Install all? [y/N]' -Default 'n' -TimeoutSeconds 5
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Prompt,
        [Parameter(Mandatory)]
        [string]$Default,
        [int]$TimeoutSeconds = 5
    )
    if ([Console]::IsInputRedirected) {
        return $Default
    }
    $InputHandle = [WindowsSetup.ConsoleNative]::GetStdHandle(-10)
    [uint32]$OriginalMode = 0
    $RestoreConsoleMode = $InputHandle -ne [IntPtr]::Zero -and
        [WindowsSetup.ConsoleNative]::GetConsoleMode($InputHandle, [ref]$OriginalMode)
    if ($RestoreConsoleMode) {
        $NoQuickEditMode = [uint32](($OriginalMode -bor 0x0080) -band 0xFFFFFFBF)
        if (-not [WindowsSetup.ConsoleNative]::SetConsoleMode($InputHandle, $NoQuickEditMode)) {
            $RestoreConsoleMode = $False
        }
    }
    try {
        $Deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $LastShown = -1
        while ($True) {
            $Remaining = [Math]::Max(0, [Math]::Ceiling(
                ($Deadline - [DateTime]::UtcNow).TotalSeconds
            ))
            if ($Remaining -ne $LastShown) {
                [Console]::Write("`r$Prompt [$Remaining] ")
                $LastShown = $Remaining
            }
            if ([Console]::KeyAvailable) {
                $Key = [Console]::ReadKey($True)
                if ($Key.Key -eq [ConsoleKey]::Enter) {
                    [Console]::WriteLine("`r$Prompt [$Remaining] $Default")
                    return $Default
                }
                if (-not [char]::IsControl($Key.KeyChar)) {
                    [Console]::WriteLine("`r$Prompt [$Remaining] $($Key.KeyChar)")
                    return [string]$Key.KeyChar
                }
            }
            if ([DateTime]::UtcNow -ge $Deadline) {
                [Console]::WriteLine("`r$Prompt [0] $Default")
                return $Default
            }
            Start-Sleep -Milliseconds 100
        }
    } finally {
        if ($RestoreConsoleMode) {
            [WindowsSetup.ConsoleNative]::SetConsoleMode($InputHandle, $OriginalMode) | Out-Null
        }
    }
}

#endregion

#region Downloads and GitHub

function Get-File {
    <#
    .SYNOPSIS
        Downloads a file with retries and optional SHA-256 verification.
    .DESCRIPTION
        Downloads to a staging file inside -WorkPath, verifies size and
        optional hash, then moves it to -Out. Retries up to 3 times.
    .PARAMETER Url
        URL to download.
    .PARAMETER Out
        Final destination path.
    .PARAMETER ExpectedSha256
        Optional expected SHA-256 hex digest.
    .PARAMETER WorkPath
        Directory for the staging download. Defaults to $Env:TEMP.
    .EXAMPLE
        Get-File -Url 'https://aka.ms/getwinget' -Out $Pkg
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Url,
        [Parameter(Mandatory)]
        [string]$Out,
        [string]$ExpectedSha256,
        [string]$WorkPath = $Env:TEMP
    )
    $DownloadPath = Join-Path $WorkPath ([IO.Path]::GetFileName($Out) + ".$PID.download")
    for ($I = 0; $I -lt 3; $I++) {
        try {
            Remove-Item $DownloadPath -Force -ErrorAction SilentlyContinue
            Invoke-WebRequest $Url -OutFile $DownloadPath -TimeoutSec 60 -UseBasicParsing -ErrorAction Stop
            $Download = Get-Item $DownloadPath -ErrorAction Stop
            if ($Download.Length -eq 0) {
                throw "Downloaded file was empty: $Url"
            }
            if ($ExpectedSha256) {
                $ActualSha256 = (Get-FileHash $DownloadPath -Algorithm SHA256).Hash
                if ($ActualSha256 -ne $ExpectedSha256.ToUpperInvariant()) {
                    throw "SHA-256 mismatch for $Url. Expected $ExpectedSha256, got $ActualSha256"
                }
            }
            Move-Item $DownloadPath $Out -Force -ErrorAction Stop
            return
        } catch {
            if ($I -eq 2) {
                throw "Download failed after 3 attempts: $Url - $($_.Exception.Message)"
            }
            Start-Sleep -Seconds 2
        }
    }
}

function Get-RawRepositoryFile {
    <#
    .SYNOPSIS
        Downloads a file from the raw GitHub repository.
    .DESCRIPTION
        Thin wrapper over Get-File using the dotfiles raw base URL.
    .PARAMETER RelativePath
        Path relative to the repository root, e.g.
        'windows/winget-packages.txt'.
    .PARAMETER Out
        Destination path.
    .PARAMETER BaseUrl
        Raw content base URL.
    .PARAMETER WorkPath
        Directory for the staging download.
    .EXAMPLE
        Get-RawRepositoryFile -RelativePath 'windows/winget-packages.txt' -Out $List
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath,
        [Parameter(Mandatory)]
        [string]$Out,
        [string]$BaseUrl = 'https://raw.githubusercontent.com/almostlight/dotfiles/main',
        [string]$WorkPath = $Env:TEMP
    )
    Get-File -Url "$BaseUrl/$RelativePath" -Out $Out -WorkPath $WorkPath
}

function Get-LatestGitHubAsset {
    <#
    .SYNOPSIS
        Gets the download URL and SHA-256 of an asset from a GitHub release.
    .DESCRIPTION
        Queries the latest release of a repository and matches one asset by
        exact name or wildcard pattern. Uses $Env:GITHUB_TOKEN when set and
        retries once after 60 seconds on rate limiting.
    .PARAMETER Repository
        Repository in 'owner/name' form.
    .PARAMETER AssetName
        Exact asset name to match.
    .PARAMETER AssetPattern
        Wildcard pattern to match when -AssetName is not given.
    .PARAMETER MaxRetries
        Number of retries after a rate-limit response.
    .EXAMPLE
        $Asset = Get-LatestGitHubAsset -Repository 'ryanoasis/nerd-fonts' -AssetName 'FiraCode.zip'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Repository,
        [string]$AssetName,
        [string]$AssetPattern,
        [int]$MaxRetries = 1
    )
    $Headers = @{ 'User-Agent' = 'WindowsSetup' }
    if (-not [string]::IsNullOrEmpty($Env:GITHUB_TOKEN)) {
        $Headers['Authorization'] = "token $Env:GITHUB_TOKEN"
    }
    $Attempt = 0
    while ($True) {
        try {
            $Release = Invoke-RestMethod `
                -Uri "https://api.github.com/repos/$Repository/releases/latest" `
                -Headers $Headers `
                -ErrorAction Stop
            $Asset = $Null
            if ($AssetName) {
                $Asset = $Release.assets | Where-Object name -eq $AssetName | Select-Object -First 1
            } elseif ($AssetPattern) {
                $Asset = $Release.assets | Where-Object { $_.name -like $AssetPattern } | Select-Object -First 1
            }
            if (-not $Asset) {
                $Wanted = if ($AssetName) { $AssetName } else { $AssetPattern }
                throw "GitHub release asset was not found: $Repository/$Wanted"
            }
            return [pscustomobject]@{
                Url = $Asset.browser_download_url
                Sha256 = if ($Asset.digest -match '^sha256:([a-f0-9]{64})$') { $Matches[1] } else { $Null }
            }
        } catch {
            $Attempt++
            if ($_.Exception.Message -match 'rate limit' -and $Attempt -le $MaxRetries) {
                Write-SetupLog -Msg 'GitHub rate limit hit, retrying after 60 seconds...' -Type 'WARN'
                Start-Sleep -Seconds 60
                continue
            }
            throw "GitHub API request failed: $($_.Exception.Message)"
        }
    }
}

#endregion

#region System helpers

function Repair-EnvironmentBlock {
    <#
    .SYNOPSIS
        Merges environment variables that this process holds twice in different case.
    .DESCRIPTION
        Windows compares variable names case-insensitively, but a block inherited
        from an MSYS2 or Cygwin shell can still list the same name twice (TMP and
        tmp). Start-Process copies the environment into a case-insensitive table
        and throws 'Item has already been added' on such a block, which makes every
        child process - relaunch, elevated run, background step - fail. This keeps
        one entry per name, preferring the upper-case spelling, and logs what it
        merged. A block without duplicates is left untouched.
    .EXAMPLE
        Repair-EnvironmentBlock
    #>
    [CmdletBinding()]
    param ()
    # A normal block enumerates without errors and needs no repair
    try {
        $Null = [Environment]::GetEnvironmentVariables()
        return
    } catch {
    }

    $Block = [WindowsSetup.EnvironmentNative]::GetEnvironmentStringsW()
    if ($Block -eq [IntPtr]::Zero) {
        return
    }
    $Entries = @()
    try {
        $Cursor = $Block
        while ($True) {
            $Entry = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($Cursor)
            if (-not $Entry) {
                break
            }
            $Entries += $Entry
            # Entries are null-terminated UTF-16 strings, so skip two bytes per character
            $Cursor = [IntPtr]::Add($Cursor, 2 * ($Entry.Length + 1))
        }
    } finally {
        [void][WindowsSetup.EnvironmentNative]::FreeEnvironmentStringsW($Block)
    }

    # Group by name, ignoring case, so duplicated spellings land in one group
    $Groups = @{}
    foreach ($Entry in $Entries) {
        $Separator = $Entry.IndexOf('=')
        if ($Separator -lt 1) {
            continue    # the '=C:=C:\...' current-directory entries carry no name
        }
        $Name = $Entry.Substring(0, $Separator)
        if ($Groups.ContainsKey($Name)) {
            $Groups[$Name] += @($Entry)
        } else {
            $Groups[$Name] = @($Entry)
        }
    }

    $Merged = @()
    foreach ($Name in @($Groups.Keys)) {
        $Variants = @($Groups[$Name])
        if ($Variants.Count -lt 2) {
            continue
        }
        $Chosen = $Variants[0]
        foreach ($Variant in $Variants) {
            $VariantName = $Variant.Substring(0, $Variant.IndexOf('='))
            if ($VariantName -ceq $VariantName.ToUpperInvariant()) {
                $Chosen = $Variant
                break
            }
        }
        $ChosenName = $Chosen.Substring(0, $Chosen.IndexOf('='))
        $ChosenValue = $Chosen.Substring($Chosen.IndexOf('=') + 1)
        # Deleting a name removes one spelling; drop every variant, then re-add one
        foreach ($Variant in $Variants) {
            [Environment]::SetEnvironmentVariable($ChosenName, $null)
        }
        [Environment]::SetEnvironmentVariable($ChosenName, $ChosenValue)
        $Merged += $Name
    }

    if ($Merged.Count -eq 0) {
        return
    }
    Write-SetupLog -Msg "Merged duplicate environment variable(s) $(($Merged | Sort-Object) -join ', ') so child processes can inherit the environment" -Type 'WARN'
    try {
        $Null = [Environment]::GetEnvironmentVariables()
    } catch {
        Write-SetupLog -Msg "The environment block still cannot be enumerated: $($_.Exception.Message)" -Type 'WARN'
    }
}

function Restart-ExplorerShell {
    <#
    .SYNOPSIS
        Restarts the Explorer shell without opening a window.
    .DESCRIPTION
        Stops all explorer processes and starts explorer.exe hidden with the
        /factory switch so pending taskbar/registry changes apply.
    .EXAMPLE
        Restart-ExplorerShell
    #>
    [CmdletBinding()]
    param ()
    Get-Process -Name 'explorer' -ErrorAction SilentlyContinue |
        ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction Stop }
    Start-Process `
        -FilePath (Join-Path $Env:WINDIR 'explorer.exe') `
        -ArgumentList '/factory' `
        -WindowStyle Hidden `
        -ErrorAction Stop | Out-Null
}

function Open-SetupLog {
    <#
    .SYNOPSIS
        Opens a log file for the user, preferring Notepad.
    .DESCRIPTION
        The setup runs elevated, and on Windows 11 'notepad.exe' activates the
        packaged Notepad, which a high-integrity process cannot activate - that
        is why nothing opened. An editor that is not packaged is therefore tried
        first while elevated, the shell association is used when not, and the
        file is finally revealed in Explorer so it is one double-click away.
        Returns $True when one of those started.
    .PARAMETER Path
        Log file to open.
    .EXAMPLE
        if (-not (Open-SetupLog -Path $Script:LogPath)) { Write-Host $Script:LogPath }
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-SetupLog -Msg "Log file to open does not exist: $Path" -Type 'WARN'
        return $False
    }
    $Principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    $Elevated = $Principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $Candidates = @()
    if ($Elevated) {
        $Code = (Get-Command code.cmd -ErrorAction SilentlyContinue).Source
        if ($Code) {
            $Candidates += $Code
        }
        $Candidates += (Join-Path $Env:WINDIR 'System32\notepad.exe')
    }
    # The shell resolves the user's association, which is the right thing to do
    # whenever the caller is not restricted
    $Candidates += $Path
    foreach ($Candidate in $Candidates) {
        if (-not (Test-Path -LiteralPath $Candidate -PathType Leaf)) {
            continue
        }
        try {
            Start-Process -FilePath $Candidate -ArgumentList "`"$Path`"" -ErrorAction Stop | Out-Null
            Write-SetupLog -Msg "Opened the log with $Candidate"
            return $True
        } catch {
            Write-SetupLog -Msg "Could not open the log with $Candidate`: $($_.Exception.Message)" -Type 'WARN'
        }
    }
    try {
        Start-Process -FilePath (Join-Path $Env:WINDIR 'explorer.exe') -ArgumentList "/select,`"$Path`"" -ErrorAction Stop | Out-Null
        Write-SetupLog -Msg "Could not start an editor; selected the log in Explorer instead: $Path" -Type 'WARN'
        return $True
    } catch {
        Write-SetupLog -Msg "Could not even select $Path in Explorer: $($_.Exception.Message)" -Type 'WARN'
    }
    return $False
}

function Get-ShellPath {
    <#
    .SYNOPSIS
        Returns PowerShell 7 when it is installed, otherwise Windows PowerShell.
    .DESCRIPTION
        Child processes have to be started with whichever of the two exists: pwsh
        is installed by the packages step, so a first run may not have it yet.
        Returns $null when neither is on the machine, leaving the decision about
        whether that is fatal to the caller.
    .EXAMPLE
        $Shell = Get-ShellPath
        if (-not $Shell) { throw 'Could not find PowerShell to run the elevated setup.' }
    #>
    [CmdletBinding()]
    param ()
    $Shell = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $Shell) {
        $Shell = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    }
    return $Shell
}

function New-SetupLink {
    <#
    .SYNOPSIS
        Links a source into place, logging a warning instead of throwing.
    .DESCRIPTION
        Set-SymbolicLink throws when the link cannot be created, which is right
        for a step that must not continue. Most deployment call sites want to
        record the failure and carry on, so this wrapper owns that decision and
        the message format in one place.
    .PARAMETER Source
        Existing file or directory to link to.
    .PARAMETER Target
        Link path to create.
    .EXAMPLE
        New-SetupLink -Source $Item.FullName -Target $Target
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Source,
        [Parameter(Mandatory)]
        [string]$Target
    )
    try {
        Set-SymbolicLink -Source $Source -Target $Target
        return $True
    } catch {
        Write-SetupLog -Msg ('Failed to create symlink for {0} -> {1}: {2}' -f $Source, $Target, $_.Exception.Message) -Type 'WARN'
        return $False
    }
}

function Set-SymbolicLink {
    <#
    .SYNOPSIS
        Creates a symbolic link to a file or directory, replacing any existing target.
    .DESCRIPTION
        Creates the target's parent directory when missing and verifies the
        source exists before linking. An existing link is replaced in place; an
        existing real file or directory is moved into .backup\<timestamp> first,
        so replacing it never deletes what was there.
    .PARAMETER Source
        Existing file or directory to link to.
    .PARAMETER Target
        Link path to create.
    .EXAMPLE
        Set-SymbolicLink -Source $Src -Target $Dst
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Source,
        [Parameter(Mandatory)]
        [string]$Target
    )
    $BackupPath = $null
    $FullTarget = $null
    if (-not (Test-Path -LiteralPath $Source)) {
        throw "Source does not exist: $Source"
    }
    $TargetItem = Get-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
    if ($TargetItem) {
        $ExistingLink = if ($TargetItem.LinkType) {
            @($TargetItem.Target) | Select-Object -First 1
        } else {
            $null
        }
        if ($ExistingLink -and ($ExistingLink -eq $Source)) {
            return
        }
        if ($ExistingLink) {
            Remove-Item -LiteralPath $Target -Force -ErrorAction Stop
        } else {
            $HomeDir = if ($Script:BasePath) { $Script:BasePath } else { [Environment]::GetFolderPath('UserProfile') }
            $FullTarget = [System.IO.Path]::GetFullPath($TargetItem.FullName)
            $RelativePath = if ($FullTarget.StartsWith($HomeDir, [System.StringComparison]::OrdinalIgnoreCase)) {
                $FullTarget.Substring($HomeDir.Length).TrimStart('\')
            } else {
                $FullTarget.Substring(0, 1) + $FullTarget.Substring(2)
            }
            $BackupPath = Join-Path (Join-Path $HomeDir '.backup') (
                Join-Path (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') $RelativePath
            )
            $BackupParent = Split-Path -Parent $BackupPath
            if (-not (Test-Path -LiteralPath $BackupParent -PathType Container)) {
                New-Item -ItemType Directory -Force -Path $BackupParent | Out-Null
            }
            Move-Item -LiteralPath $FullTarget -Destination $BackupPath -Force -ErrorAction Stop
            Write-SetupLog -Msg "Moved existing $FullTarget to $BackupPath before linking"
        }
    }
    $ParentDir = Split-Path -Parent $Target
    if (-not (Test-Path $ParentDir -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $ParentDir | Out-Null
    }
    try {
        New-Item -ItemType SymbolicLink -Path $Target -Target $Source -ErrorAction Stop | Out-Null
    } catch {
        # Only reached when the link could not be created, e.g. without the
        # symlink privilege: put the original back instead of leaving it behind
        if ($BackupPath -and $FullTarget -and -not (Test-Path -LiteralPath $FullTarget)) {
            Move-Item -LiteralPath $BackupPath -Destination $FullTarget -Force -ErrorAction SilentlyContinue
            Write-SetupLog -Msg "Could not link $Target, restored the original from $BackupPath" -Type 'WARN'
        }
        throw
    }
}

function Set-RegistryValue {
    <#
    .SYNOPSIS
        Sets a registry value, logging a warning instead of throwing on failure.
    .DESCRIPTION
        Best-effort wrapper around Set-ItemProperty for non-critical settings.
    .PARAMETER Path
        Registry key path, e.g. 'HKCU:\Software\...\Advanced'.
    .PARAMETER Name
        Value name. Use '(default)' for the default value.
    .PARAMETER Value
        Value to set.
    .PARAMETER Type
        Registry value type: String, DWord, Binary, etc.
    .EXAMPLE
        Set-RegistryValue -Path $Key -Name 'TaskbarAl' -Value 0 -Type DWord
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Path,
        [Parameter(Mandatory)]
        [string]$Name,
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$Value,
        [string]$Type = 'String'
    )
    try {
        Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type $Type -ErrorAction Stop | Out-Null
    } catch {
        Write-SetupLog -Msg ('Failed to set registry {0}\"{1}": {2}' -f $Path, $Name, $_.Exception.Message) -Type 'WARN'
    }
}

function Get-WindowsFeatureState {
    <#
    .SYNOPSIS
        Returns the state of an online Windows optional feature via dism.exe.
    .DESCRIPTION
        Uses the dism.exe CLI instead of Get-WindowsOptionalFeature because the
        DISM WMI provider class is not registered on some machines, which makes
        the cmdlet fail with 'Class not registered'. Requires elevation.
    .PARAMETER FeatureName
        Feature name, e.g. 'Microsoft-Hyper-V'.
    .EXAMPLE
        $State = Get-WindowsFeatureState -FeatureName 'Microsoft-Hyper-V'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$FeatureName
    )
    $Output = & dism.exe /online /get-featureinfo /featurename:$FeatureName 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "dism get-featureinfo failed for $FeatureName with exit code $LASTEXITCODE"
    }
    $Match = [regex]::Match($Output, '(?im)^\s*State\s*:\s*(.+?)\s*$')
    if (-not $Match.Success) {
        throw "Could not parse dism state for $FeatureName"
    }
    return $Match.Groups[1].Value
}

function Get-WindowsFeatureStateMap {
    <#
    .SYNOPSIS
        Returns a map of all online Windows optional features to their state.
    .DESCRIPTION
        Uses a single dism.exe /get-features call instead of one
        /get-featureinfo call per feature. Features not present on the system
        build are simply absent from the map. Requires elevation.
    .EXAMPLE
        $States = Get-WindowsFeatureStateMap
        $States['Microsoft-Hyper-V-All']
    #>
    [CmdletBinding()]
    param ()
    $Output = (& dism.exe /online /get-features 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "dism get-features failed with exit code $LASTEXITCODE"
    }
    $Map = @{}
    $Pattern = '(?im)^\s*Feature Name\s*:\s*(?<name>.+?)\s*[\r\n]+^\s*State\s*:\s*(?<state>.+?)\s*$'
    foreach ($Match in [regex]::Matches($Output, $Pattern)) {
        $Map[$Match.Groups['name'].Value] = $Match.Groups['state'].Value
    }
    return $Map
}

function Enable-HyperV {
    <#
    .SYNOPSIS
        Enables the Hyper-V feature (plus WSL platform features) by default.
    .DESCRIPTION
        Enables Microsoft-Hyper-V-All (hypervisor, platform, and management
        tools), VirtualMachinePlatform, and Microsoft-Windows-Subsystem-Linux
        via dism.exe /norestart. Skips features that are already enabled.
        A restart is required for the hypervisor to fully start. Requires
        elevation.
    .EXAMPLE
        Enable-HyperV
    #>
    [CmdletBinding()]
    param ()
    $Features = @(
        'Microsoft-Hyper-V-All'
        'VirtualMachinePlatform'
        'Microsoft-Windows-Subsystem-Linux'
    )
    $FeatureStates = Get-WindowsFeatureStateMap
    foreach ($Feature in $Features) {
        $State = if ($FeatureStates.ContainsKey($Feature)) { $FeatureStates[$Feature] } else { 'NotPresent' }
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
