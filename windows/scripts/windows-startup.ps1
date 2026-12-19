param(
    [switch]$BarWatchdog
)

# Second stage of the logon startup. windows-startup-launcher.exe has already
# created komorebi, whkd, PowerToys, the bar, and AutoHotkey at high priority by
# the time this runs; everything here is the idempotent remainder, so running
# the script on its own still brings the desktop up.

$ErrorActionPreference = "Stop"

$BasePath = [Environment]::GetFolderPath("UserProfile")
$ProgramFiles = ${env:ProgramFiles}

$komorebic = Join-Path $ProgramFiles "komorebi\bin\komorebic.exe"
$autoHotkey = Join-Path $ProgramFiles "AutoHotkey\v2\AutoHotkey.exe"
$powerToys = Join-Path $env:LOCALAPPDATA "PowerToys\PowerToys.exe"
$launcher = Join-Path $BasePath "scripts\windows-startup-launcher.exe"
$processPriority = [Diagnostics.ProcessPriorityClass]::High

function Test-DisplayDuplication {
    # In duplicate (mirrored) mode every screen reports the same bounds
    Add-Type -AssemblyName System.Windows.Forms
    $Screens = [System.Windows.Forms.Screen]::AllScreens
    if ($Screens.Count -lt 2) { return $false }
    $DistinctBounds = @($Screens | ForEach-Object { "$($_.Bounds.X),$($_.Bounds.Y),$($_.Bounds.Width),$($_.Bounds.Height)" } | Select-Object -Unique)
    return $DistinctBounds.Count -eq 1
}

if ($BarWatchdog) {
    $bar = Join-Path $ProgramFiles "komorebi\bin\komorebi-bar.exe"
    $barConfigs = @(@(
        (Join-Path $BasePath "komorebi.bar.json"),
        (Join-Path $BasePath "komorebi.bar.1.json")
    ) | Where-Object { Test-Path $_ -PathType Leaf })
    $mutex = New-Object Threading.Mutex($false, "WindowsSetup.KomorebiBarWatchdog")
    $ownsMutex = $false

    try {
        try {
            $ownsMutex = $mutex.WaitOne(0)
        } catch [Threading.AbandonedMutexException] {
            $ownsMutex = $true
        }

        if (-not $ownsMutex) {
            return
        }

        while ($true) {
            if (-not (Get-Process -Name "komorebi" -ErrorAction SilentlyContinue)) {
                if (Test-Path $launcher -PathType Leaf) {
                    # Creates komorebi and whkd in parallel at high priority and
                    # skips whichever of them is already running
                    try {
                        & $launcher komorebi whkd
                    } catch {
                        Write-Warning "Could not start komorebi from the launcher: $($_.Exception.Message)"
                    }
                } else {
                    try {
                        Start-Process $komorebic `
                            -ArgumentList @("start", "--whkd") `
                            -WorkingDirectory $BasePath `
                            -WindowStyle Hidden `
                            -ErrorAction Stop
                    } catch {
                        Write-Error "Could not start komorebi: $($_.Exception.Message)"
                    }
                }
            }

            # Exactly one whkd: a duplicate fires every hotkey twice, and a whkd
            # left behind by a previous komorebi only idles next to the new one
            $whkdProcesses = @(Get-Process -Name "whkd" -ErrorAction SilentlyContinue | Sort-Object Id)
            if ($whkdProcesses) {
                $keepWhkd = if (Get-Process -Name "komorebi" -ErrorAction SilentlyContinue) { 1 } else { 0 }
                foreach ($extra in ($whkdProcesses | Select-Object -Skip $keepWhkd)) {
                    try {
                        Stop-Process -Id $extra.Id -Force -ErrorAction Stop
                        Write-Warning "Stopped extra whkd (PID $($extra.Id))"
                    } catch {
                        Write-Error "Could not stop extra whkd PID $($extra.Id): $($_.Exception.Message)"
                    }
                }
            }

            $barProcesses = @(Get-Process -Name "komorebi-bar" -ErrorAction SilentlyContinue)
            # On duplicated displays a second bar would stack on top of the first
            $desiredBarCount = if (Test-DisplayDuplication) { 1 } else { $barConfigs.Count }
            for ($index = 0; $index -lt $desiredBarCount; $index++) {
                if ($barProcesses.Count -le $index) {
                    $barConfig = $barConfigs[$index]
                    if (-not (Test-Path $barConfig -PathType Leaf)) {
                        Write-Error "Komorebi bar configuration was not found: $barConfig"
                        continue
                    }

                try {
                    Start-Process $bar `
                        -ArgumentList @("--config", $barConfig) `
                        -WorkingDirectory $BasePath `
                        -WindowStyle Hidden `
                        -ErrorAction Stop
                } catch {
                    Write-Error "Could not start komorebi-bar for monitor $index`: $($_.Exception.Message)"
                }
                }
            }

            if ($barProcesses.Count -gt $desiredBarCount) {
                foreach ($extra in ($barProcesses | Select-Object -Skip $desiredBarCount)) {
                    try {
                        Stop-Process -Id $extra.Id -Force -ErrorAction Stop
                        Write-Warning "Stopped extra komorebi-bar (PID $($extra.Id)); displays are duplicated"
                    } catch {
                        Write-Error "Could not stop extra komorebi-bar PID $($extra.Id): $($_.Exception.Message)"
                    }
                }
            }

            foreach ($process in (Get-Process -Name @("komorebi", "whkd") -ErrorAction SilentlyContinue)) {
                try {
                    $process.PriorityClass = $processPriority
                } catch {
                    Write-Error "Could not set priority for $($process.ProcessName): $($_.Exception.Message)"
                }
            }

            Start-Sleep -Seconds 2
        }
    } finally {
        if ($ownsMutex) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
    return
}

function Set-StartupProcessPriority {
    param(
        [string[]]$Names
    )

    # A priority that cannot be raised must not take the rest of the logon down
    foreach ($process in (Get-Process -Name $Names -ErrorAction SilentlyContinue)) {
        try {
            $process.PriorityClass = $processPriority
        } catch {
            Write-Warning "Could not set priority for $($process.ProcessName): $($_.Exception.Message)"
        }
    }
}

Set-StartupProcessPriority @("komorebi", "whkd", "komorebi-bar")

$powerToysProcesses = Get-Process -Name "PowerToys" -ErrorAction SilentlyContinue
if (-not $powerToysProcesses) {
    if (-not (Test-Path $powerToys -PathType Leaf)) {
        Write-Error "PowerToys executable was not found: $powerToys"
    } else {
        Start-Process $powerToys `
            -WorkingDirectory (Split-Path $powerToys) `
            -WindowStyle Hidden `
            -ErrorAction Stop
    }
}

Set-StartupProcessPriority "PowerToys"

$masterScript = Join-Path $BasePath "scripts\autohotkey\master.ahk"
$masterScriptRunning = Get-CimInstance Win32_Process -Filter "Name LIKE 'AutoHotkey%'" |
    Where-Object { $_.CommandLine -and $_.CommandLine -like "*$masterScript*" }
if (-not $masterScriptRunning) {
    if (-not (Test-Path $autoHotkey -PathType Leaf)) {
        throw "AutoHotkey executable was not found: $autoHotkey"
    }
    if (-not (Test-Path $masterScript -PathType Leaf)) {
        throw "AutoHotkey script was not found: $masterScript"
    }

    Start-Process $autoHotkey `
        -ArgumentList $masterScript `
        -WorkingDirectory (Split-Path $masterScript) `
        -WindowStyle Hidden `
        -ErrorAction Stop
    Start-Sleep -Milliseconds 500
    $masterScriptRunning = Get-CimInstance Win32_Process -Filter "Name LIKE 'AutoHotkey%'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like "*$masterScript*" }
    if (-not $masterScriptRunning) {
        throw "AutoHotkey did not start from $masterScript"
    }
}

Set-StartupProcessPriority "AutoHotkey*"

# Open the programs listed in workspace-apps.json in their komorebi workspaces.
# Detached so logon is not blocked while komorebi and the apps come up.
$workspaceAppsConfig = Join-Path $BasePath "workspace-apps.json"
$workspaceAppsScript = Join-Path $BasePath "scripts\open-workspace-apps.ps1"
if ((Test-Path $workspaceAppsConfig -PathType Leaf) -and (Test-Path $workspaceAppsScript -PathType Leaf)) {
    try {
        $systemPowerShell = Join-Path $Env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        Start-Process $systemPowerShell `
            -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", "`"$workspaceAppsScript`"", "-ConfigPath", "`"$workspaceAppsConfig`"") `
            -WindowStyle Hidden `
            -ErrorAction Stop
    } catch {
        Write-Error "Could not start the workspace app launcher: $($_.Exception.Message)"
    }
}

# taskkill /f /im explorer.exe      # this is buggy    
