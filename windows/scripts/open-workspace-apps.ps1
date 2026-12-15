<#
.SYNOPSIS
    Opens configured programs in their matching komorebi workspaces.

.DESCRIPTION
    Reads a workspace-apps.json mapping from the user profile, waits for
    komorebi to be running, then for each workspace entry focuses the target
    workspace with komorebic, starts every listed program, waits for its
    window, and moves the window to the target workspace as a safety net.

    Workspace names are resolved to monitor/workspace indices from the static
    komorebi.json, so workspace names never have to be passed through the
    komorebic command line.

    Runs automatically at logon from windows-startup.ps1 when
    workspace-apps.json exists; can also be run manually.

.PARAMETER ConfigPath
    Path to the workspace-apps.json mapping. Defaults to
    %USERPROFILE%\workspace-apps.json.

.PARAMETER KomorebiConfigPath
    Path to the static komorebi.json used to resolve workspace names to
    monitor/workspace indices. Defaults to %USERPROFILE%\komorebi.json.

.PARAMETER Workspace
    Optional workspace name; only that workspace's programs are launched.

.PARAMETER KomorebiTimeoutSeconds
    How long to wait for komorebi to answer 'komorebic state'. Default 90.

.PARAMETER WindowTimeoutSeconds
    How long to wait for a launched program to show a window. Default 20.

.PARAMETER WhatIf
    Shows what would be launched and where, without starting anything,
    without calling komorebic, and without writing a log file.

.EXAMPLE
    .\open-workspace-apps.ps1
    Launches all configured programs into their workspaces.

.EXAMPLE
    .\open-workspace-apps.ps1 -Workspace "🌐" -WhatIf
    Previews what would open in the browser workspace.

.NOTES
    File Name: open-workspace-apps.ps1
    Logs are written to %USERPROFILE%\scripts\open-workspace-apps.<timestamp>.log
    unless -WhatIf is used.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [string]$ConfigPath = (Join-Path ([Environment]::GetFolderPath('UserProfile')) 'workspace-apps.json'),
    [string]$KomorebiConfigPath = (Join-Path ([Environment]::GetFolderPath('UserProfile')) 'komorebi.json'),
    [string]$Workspace,
    [int]$KomorebiTimeoutSeconds = 90,
    [int]$WindowTimeoutSeconds = 20,
    [int]$MoveRetryCount = 3,
    [int]$MoveRetryDelayMilliseconds = 800
)

$ErrorActionPreference = 'Stop'

$Script:BasePath = [Environment]::GetFolderPath('UserProfile')
$Script:KomorebicPath = Join-Path ${env:ProgramFiles} 'komorebi\bin\komorebic.exe'
$Script:LogPath = $Null
if (-not $WhatIfPreference) {
    $Script:LogPath = Join-Path $Script:BasePath ('scripts\open-workspace-apps.' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.log')
}
$Script:ErrorCount = 0

function Write-WorkspaceLog {
    <#
    .SYNOPSIS
        Writes a timestamped, leveled message to the console and the log file.
    .DESCRIPTION
        Uses Write-Host for user-facing output and appends to
        $Script:LogPath unless -WhatIf is set (WhatIf never creates log files).
    .PARAMETER Msg
        The message to log.
    .PARAMETER Type
        Severity level: INFO, WARN, ERROR, SUCCESS, or WHATIF.
    .EXAMPLE
        Write-WorkspaceLog -Msg 'Done' -Type 'SUCCESS'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Msg,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'WHATIF')]
        [string]$Type = 'INFO'
    )
    $Line = '[{0}][{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Type, $Msg
    Write-Host $Line
    if (-not $WhatIfPreference -and $Script:LogPath) {
        $LogDir = Split-Path $Script:LogPath -Parent
        if (-not (Test-Path $LogDir -PathType Container)) {
            New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
        }
        Add-Content -Path $Script:LogPath -Value $Line -Encoding UTF8
    }
}

function Invoke-Komorebic {
    <#
    .SYNOPSIS
        Runs komorebic with the given arguments and returns its output.
    .DESCRIPTION
        Throws with the exit code when komorebic reports failure.
    .PARAMETER Arguments
        Arguments passed to komorebic.exe.
    .EXAMPLE
        Invoke-Komorebic -Arguments @('state')
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string[]]$Arguments
    )
    $Output = & $Script:KomorebicPath @Arguments | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "komorebic $($Arguments -join ' ') exited with code $LASTEXITCODE"
    }
    return $Output
}

function Get-WorkspaceTargetMap {
    <#
    .SYNOPSIS
        Maps workspace names to monitor/workspace indices from komorebi.json.
    .DESCRIPTION
        Reads the static komorebi configuration as UTF-8 and returns a hashtable
        of workspace name -> @{ Monitor = <index>; Index = <index> }.
    .PARAMETER Path
        Path to the static komorebi.json.
    .EXAMPLE
        Get-WorkspaceTargetMap -Path "$Env:USERPROFILE\komorebi.json"
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )
    $Config = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $Map = @{}
    $Monitors = @($Config.monitors)
    for ($MonitorIndex = 0; $MonitorIndex -lt $Monitors.Count; $MonitorIndex++) {
        $Workspaces = @($Monitors[$MonitorIndex].workspaces)
        for ($WorkspaceIndex = 0; $WorkspaceIndex -lt $Workspaces.Count; $WorkspaceIndex++) {
            $Name = [string]$Workspaces[$WorkspaceIndex].name
            if (-not $Map.ContainsKey($Name)) {
                $Map[$Name] = @{ Monitor = $MonitorIndex; Index = $WorkspaceIndex }
            }
        }
    }
    return $Map
}

function Wait-ForKomorebi {
    <#
    .SYNOPSIS
        Waits until komorebi answers 'komorebic state'.
    .PARAMETER TimeoutSeconds
        Maximum time to wait.
    .EXAMPLE
        Wait-ForKomorebi -TimeoutSeconds 90
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [int]$TimeoutSeconds
    )
    $Deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        try {
            [void](Invoke-Komorebic -Arguments @('state'))
            Write-WorkspaceLog -Msg 'komorebi is responding' -Type 'INFO'
            return
        } catch {
            if ((Get-Date) -ge $Deadline) {
                throw "komorebi did not respond to 'komorebic state' within $TimeoutSeconds seconds"
            }
            Start-Sleep -Seconds 2
        }
    }
}

function Get-StateWorkspace {
    <#
    .SYNOPSIS
        Resolves a workspace object from 'komorebic state' output.
    .DESCRIPTION
        Tolerates both state schemas: older komorebi exposes
        monitors[m].workspaces[i] directly, newer builds wrap collections in
        an 'elements' property (monitors[0].elements[m].workspaces.elements[i]).
    .PARAMETER State
        Parsed output of 'komorebic state'.
    .PARAMETER Monitor
        Zero-indexed monitor number.
    .PARAMETER WorkspaceIndex
        Zero-indexed workspace number on that monitor.
    .EXAMPLE
        Get-StateWorkspace -State $State -Monitor 0 -WorkspaceIndex 0
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [pscustomobject]$State,
        [Parameter(Mandatory)]
        [int]$Monitor,
        [Parameter(Mandatory)]
        [int]$WorkspaceIndex
    )
    $Monitors = @($State.monitors)
    if ($Monitors.Count -gt 0 -and $Monitors[0].PSObject.Properties['elements']) {
        $MonitorList = @($Monitors[0].elements)
    } else {
        $MonitorList = $Monitors
    }
    if ($Monitor -ge $MonitorList.Count) { return $Null }
    $Workspaces = @($MonitorList[$Monitor].workspaces)
    if ($Workspaces.Count -eq 1 -and $Workspaces[0].PSObject.Properties['elements']) {
        $Workspaces = @($Workspaces[0].elements)
    }
    if ($WorkspaceIndex -ge $Workspaces.Count) { return $Null }
    return $Workspaces[$WorkspaceIndex]
}

function Test-WindowInWorkspace {
    <#
    .SYNOPSIS
        Checks whether a window handle is on the given monitor/workspace.
    .PARAMETER State
        Parsed output of 'komorebic state'.
    .PARAMETER Monitor
        Zero-indexed monitor number.
    .PARAMETER WorkspaceIndex
        Zero-indexed workspace number on that monitor.
    .PARAMETER Hwnd
        Window handle to look for.
    .EXAMPLE
        Test-WindowInWorkspace -State $State -Monitor 0 -WorkspaceIndex 2 -Hwnd $Hwnd
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [pscustomobject]$State,
        [Parameter(Mandatory)]
        [int]$Monitor,
        [Parameter(Mandatory)]
        [int]$WorkspaceIndex,
        [Parameter(Mandatory)]
        [IntPtr]$Hwnd
    )
    $Workspace = Get-StateWorkspace -State $State -Monitor $Monitor -WorkspaceIndex $WorkspaceIndex
    if (-not $Workspace) { return $false }
    $Json = $Workspace | ConvertTo-Json -Depth 30 -Compress
    return $Json -match ('"hwnd":' + $Hwnd.ToInt64() + '([,}\]])')
}

function Start-AppInWorkspace {
    <#
    .SYNOPSIS
        Starts one configured app and places its window on the target workspace.
    .DESCRIPTION
        Focuses the target workspace, launches the app unless it is already
        running, waits for its main window, then verifies (and if needed
        forces with 'move-to-workspace') that the window sits on the target
        workspace.
    .PARAMETER WorkspaceName
        Name of the target workspace (for logging).
    .PARAMETER Target
        Hashtable with Monitor and Index of the target workspace.
    .PARAMETER App
        App entry from workspace-apps.json.
    .EXAMPLE
        Start-AppInWorkspace -WorkspaceName '🌐' -Target $Target -App $App
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory)]
        [string]$WorkspaceName,
        [Parameter(Mandatory)]
        [hashtable]$Target,
        [Parameter(Mandatory)]
        [pscustomobject]$App
    )
    if (-not $App.name -or -not $App.path) {
        throw "App entry in workspace '$WorkspaceName' needs both 'name' and 'path'"
    }
    $ExePath = [Environment]::ExpandEnvironmentVariables([string]$App.path)
    $ProcessName = if ($App.processName) { [string]$App.processName } else { [System.IO.Path]::GetFileNameWithoutExtension($ExePath) }
    $AppArgs = if ($App.args) { [string]$App.args } else { '' }

    $AlreadyRunning = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue)
    if ($AlreadyRunning.Count -gt 0) {
        Write-WorkspaceLog -Msg "$($App.name) is already running (PID $(($AlreadyRunning | ForEach-Object { $_.Id }) -join ', ')); not launching again" -Type 'INFO'
        return
    }

    $TargetDescription = "workspace '$WorkspaceName' (monitor $($Target.Monitor), index $($Target.Index))"
    if (-not $PSCmdlet.ShouldProcess($TargetDescription, "start $($App.name)")) {
        Write-WorkspaceLog -Msg "Would start $($App.name) ($ExePath $AppArgs) in $TargetDescription" -Type 'WHATIF'
        return
    }

    Invoke-Komorebic -Arguments @('focus-monitor-workspace', "$($Target.Monitor)", "$($Target.Index)") | Out-Null
    Write-WorkspaceLog -Msg "Focused $TargetDescription" -Type 'INFO'

    $StartParams = @{ FilePath = $ExePath; ErrorAction = 'Stop' }
    if ($AppArgs) { $StartParams.ArgumentList = $AppArgs }
    if ($App.workingDirectory) { $StartParams.WorkingDirectory = [Environment]::ExpandEnvironmentVariables([string]$App.workingDirectory) }
    Start-Process @StartParams
    Write-WorkspaceLog -Msg "Started $($App.name) ($ExePath $AppArgs)" -Type 'SUCCESS'

    if ($App.waitForWindow -eq $false) { return }

    $Window = $Null
    $Deadline = (Get-Date).AddSeconds($WindowTimeoutSeconds)
    while ((Get-Date) -lt $Deadline) {
        $Window = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
            Select-Object -First 1
        if ($Window) { break }
        Start-Sleep -Milliseconds 500
    }
    if (-not $Window) {
        Write-WorkspaceLog -Msg "$($App.name) did not show a window within $WindowTimeoutSeconds seconds; skipping workspace move" -Type 'WARN'
        return
    }

    for ($Attempt = 1; $Attempt -le $MoveRetryCount; $Attempt++) {
        Start-Sleep -Milliseconds $MoveRetryDelayMilliseconds
        $State = Invoke-Komorebic -Arguments @('state') | ConvertFrom-Json
        if (Test-WindowInWorkspace -State $State -Monitor $Target.Monitor -WorkspaceIndex $Target.Index -Hwnd $Window.MainWindowHandle) {
            Write-WorkspaceLog -Msg "$($App.name) is on $TargetDescription" -Type 'SUCCESS'
            return
        }
        Invoke-Komorebic -Arguments @('move-to-workspace', "$($Target.Index)") | Out-Null
        Write-WorkspaceLog -Msg "Moved focused window to $TargetDescription (attempt $Attempt of $MoveRetryCount)" -Type 'INFO'
    }
    Write-WorkspaceLog -Msg "Could not verify $($App.name) on $TargetDescription after $MoveRetryCount attempts" -Type 'WARN'
}

try {
    if (-not (Test-Path $ConfigPath -PathType Leaf)) {
        throw "Workspace app config was not found: $ConfigPath"
    }
    if (-not (Test-Path $KomorebiConfigPath -PathType Leaf)) {
        throw "Komorebi config was not found: $KomorebiConfigPath"
    }
    $KomorebicAvailable = Test-Path $Script:KomorebicPath -PathType Leaf
    if (-not $KomorebicAvailable) {
        if ($WhatIfPreference) {
            Write-WorkspaceLog -Msg "WHATIF: komorebic not found at $Script:KomorebicPath; a real run would fail" -Type 'WHATIF'
        } else {
            throw "komorebic was not found: $Script:KomorebicPath"
        }
    }

    $AppConfig = [System.IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json
    $Entries = @($AppConfig.workspaces)
    if ($Workspace) {
        $Entries = @($Entries | Where-Object { $_.name -eq $Workspace })
        if ($Entries.Count -eq 0) {
            throw "No workspace named '$Workspace' in $ConfigPath"
        }
    }
    if ($Entries.Count -eq 0) {
        Write-WorkspaceLog -Msg "No workspaces configured in $ConfigPath; nothing to do" -Type 'INFO'
        exit 0
    }

    $TargetMap = Get-WorkspaceTargetMap -Path $KomorebiConfigPath

    if ($KomorebicAvailable -and -not $WhatIfPreference) {
        Wait-ForKomorebi -TimeoutSeconds $KomorebiTimeoutSeconds
    }

    $FirstTarget = $Null
    foreach ($Entry in $Entries) {
        $Target = $TargetMap[$Entry.name]
        if (-not $Target) {
            Write-WorkspaceLog -Msg "Workspace '$($Entry.name)' was not found in $KomorebiConfigPath; skipping" -Type 'WARN'
            continue
        }
        if (-not $FirstTarget) { $FirstTarget = $Target }
        $Apps = @($Entry.apps)
        if ($Apps.Count -eq 0) {
            Write-WorkspaceLog -Msg "Workspace '$($Entry.name)': no apps configured" -Type 'INFO'
            continue
        }
        foreach ($App in $Apps) {
            try {
                Start-AppInWorkspace -WorkspaceName ([string]$Entry.name) -Target $Target -App $App
            } catch {
                $Script:ErrorCount++
                Write-WorkspaceLog -Msg "Failed to open '$($App.name)' in workspace '$($Entry.name)': $($_.Exception.Message)" -Type 'ERROR'
            }
        }
    }

    if ($FirstTarget -and $KomorebicAvailable -and -not $WhatIfPreference) {
        Invoke-Komorebic -Arguments @('focus-monitor-workspace', "$($FirstTarget.Monitor)", "$($FirstTarget.Index)") | Out-Null
        Write-WorkspaceLog -Msg "Refocused the first workspace (monitor $($FirstTarget.Monitor), index $($FirstTarget.Index))" -Type 'INFO'
    }

    if ($Script:ErrorCount -gt 0) {
        Write-WorkspaceLog -Msg "Finished with $Script:ErrorCount error(s)" -Type 'ERROR'
        exit 1
    }
    Write-WorkspaceLog -Msg 'Finished opening workspace apps' -Type 'SUCCESS'
    exit 0
} catch {
    Write-WorkspaceLog -Msg $_.Exception.Message -Type 'ERROR'
    exit 1
}
