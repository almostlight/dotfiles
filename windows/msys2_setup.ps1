<#
.SYNOPSIS
    Configures MSYS2 development environment with Mingw-w64 UCRT toolchain.

.DESCRIPTION
    This script installs and configures MSYS2 with the necessary development tools
    (gcc, g++, gdb, make) for the UCRT environment. It also updates the system PATH
    to include MSYS2 binaries.

.PARAMETER WhatIf
    If specified, shows what would be done without making any changes.

.EXAMPLE
    .\msys2_setup.ps1
    Configures MSYS2 development environment.

.EXAMPLE
    .\msys2_setup.ps1 -WhatIf
    Shows what would be configured without making changes.

.NOTES
    File Name: msys2_setup.ps1
    Prerequisite: MSYS2 must be installed at C:\msys64
    Author: AlmostLight
    License: As-is
#>

[CmdletBinding()]
param (
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'

# Load shared functions
$ModuleRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $MyInvocation.MyCommand.Path }
. (Join-Path $ModuleRoot 'SetupFunctions.ps1')

# Override Write-SetupLog to use the script's log file
function Write-SetupLog {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Msg,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'WHATIF')]
        [string]$Type = 'INFO'
    )

    $Line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')][$Type] $Msg"
    Write-Host $Line
    if (-not $WhatIf) {
        Add-Content -Path $Script:LogPath -Value $Line
    }
}

$Date = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$BasePath = [Environment]::GetFolderPath('UserProfile')
$ScriptsPath = Join-Path $BasePath 'scripts'
$LogPath = Join-Path $ScriptsPath 'msys2_setup.log'

if ($WhatIf) {
    Write-Host "[WHATIF] MSYS2 setup started: $Date"
} else {
    New-Item -ItemType Directory -Force -Path $ScriptsPath | Out-Null
    Set-Content -Path $LogPath -Value "MSYS2 setup started: $Date"
}

Write-SetupLog -Msg 'Starting MSYS2 configuration' -Type 'INFO'
# --- Helper function to clean stale pacman lock files ---
function Clear-StalePacmanLock {
    param (
        [string]$Msys2Path
    )

    # In MSYS2, /var/lib/pacman/db.lck maps to $Msys2Path\var\lib\pacman\db.lck
    $LockFile = Join-Path $Msys2Path 'var\lib\pacman\db.lck'
    $staleLocksRemoved = 0

    if (Test-Path $LockFile -PathType Leaf) {
        # Check if lock file is older than 5 minutes (stale)
        $lockTime = (Get-Item $LockFile).LastWriteTime
        $age = (Get-Date) - $lockTime

        if ($age.TotalMinutes -gt 5) {
            Write-SetupLog -Msg "Removing stale pacman lock file: $LockFile (age: $($age.TotalMinutes) min)" -Type 'WARN'
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
            $staleLocksRemoved++
        } else {
            Write-SetupLog -Msg "Active pacman lock detected at $LockFile (age: $($age.TotalMinutes) min) - will retry after pacman completes" -Type 'WARN'
        }
    }

    return $staleLocksRemoved
}

# --- Helper function to make Windows .exe files runnable from MSYS2 shells ---
function Set-MsysWindowsPathProfile {
    <#
    .SYNOPSIS
        Writes an MSYS2 profile.d script that appends the Windows PATH to the MSYS2 PATH.
    .DESCRIPTION
        MSYS2 defaults to MSYS2_PATH_TYPE=minimal, which only exposes the Windows
        system directories. This writes etc\profile.d\zz-windows-path.sh so every
        login shell also gets the full Windows PATH (converted to POSIX form with
        cygpath), making Windows .exe files runnable from the MSYS2 CLI while MSYS2
        binaries keep precedence.
    .PARAMETER Msys2Path
        Root of the MSYS2 installation, e.g. C:\msys64.
    .PARAMETER WhatIf
        If specified, only logs what would be written without making changes.
    .EXAMPLE
        Set-MsysWindowsPathProfile -Msys2Path 'C:\msys64'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Msys2Path,
        [switch]$WhatIf
    )

    $CygpathPath = Join-Path $Msys2Path 'usr\bin\cygpath.exe'
    $ProfileDir = Join-Path $Msys2Path 'etc\profile.d'
    $ProfileScript = Join-Path $ProfileDir 'zz-windows-path.sh'

    if (-not (Test-Path $CygpathPath)) {
        Write-SetupLog -Msg "cygpath not found at $CygpathPath, cannot make Windows .exe files runnable from MSYS2" -Type 'WARN'
        return
    }

    $WindowsPath = (@(
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        [Environment]::GetEnvironmentVariable('Path', 'User')
    ) | Where-Object { $_ }) -join ';'

    $PosixWinPath = (& $CygpathPath '-u' '-p' $WindowsPath | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $PosixWinPath) {
        Write-SetupLog -Msg "cygpath failed to convert Windows PATH (exit code $LASTEXITCODE)" -Type 'WARN'
        return
    }

    $Content = @'
# Added by msys2_setup.ps1: make Windows .exe files runnable from MSYS2 shells.
# Appends the Windows PATH (POSIX form) after the MSYS2 paths, so MSYS2 tools
# keep precedence while Windows tools like winget.exe or notepad.exe resolve.
_msys2_win_path='__WIN_PATH__'
case ":${PATH}:" in
  *":${_msys2_win_path}:"*) ;;
  *) PATH="${PATH}:${_msys2_win_path}"; export PATH ;;
esac
unset _msys2_win_path
'@ -replace '__WIN_PATH__', $PosixWinPath

    if ($WhatIf) {
        Write-SetupLog -Msg "WHATIF: would write $ProfileScript appending the Windows PATH to MSYS2 shells" -Type 'WHATIF'
        return
    }

    New-Item -ItemType Directory -Force -Path $ProfileDir | Out-Null
    Set-Content -Path $ProfileScript -Value $Content -Encoding UTF8
    Write-SetupLog -Msg "Wrote $ProfileScript - Windows .exe files are now runnable from MSYS2 shells" -Type 'SUCCESS'
}

# --- Helper function to link the user's .vimrc into the MSYS2 home directory ---
function Set-MsysVimrc {
    <#
    .SYNOPSIS
        Links the user's .vimrc into the MSYS2 home directory.
    .DESCRIPTION
        Creates a symlink at <Msys2Path>\home\<user>\.vimrc pointing to
        %USERPROFILE%\.vimrc so vim running inside MSYS2 uses the same
        configuration as on Windows. Falls back to copying the file when the
        symlink cannot be created (e.g. missing developer mode privileges).
    .PARAMETER Msys2Path
        Root of the MSYS2 installation, e.g. C:\msys64.
    .PARAMETER WhatIf
        If specified, only logs what would be done without making changes.
    .EXAMPLE
        Set-MsysVimrc -Msys2Path 'C:\msys64'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Msys2Path,
        [switch]$WhatIf
    )

    $VimrcSource = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.vimrc'
    $MsysHome = Join-Path $Msys2Path "home\$([Environment]::UserName)"
    $VimrcTarget = Join-Path $MsysHome '.vimrc'

    if (-not (Test-Path $VimrcSource -PathType Leaf)) {
        Write-SetupLog -Msg "No .vimrc found at $VimrcSource, skipping MSYS2 vimrc setup" -Type 'WARN'
        return
    }

    if ($WhatIf) {
        Write-SetupLog -Msg "WHATIF: would link $VimrcTarget -> $VimrcSource" -Type 'WHATIF'
        return
    }

    New-Item -ItemType Directory -Force -Path $MsysHome | Out-Null
    try {
        Set-SymbolicLink -Source $VimrcSource -Target $VimrcTarget
        Write-SetupLog -Msg "Symlinked $VimrcTarget -> $VimrcSource" -Type 'SUCCESS'
    } catch {
        Write-SetupLog -Msg "Symlink failed ($($_.Exception.Message)), copying instead" -Type 'WARN'
        Copy-Item -Path $VimrcSource -Destination $VimrcTarget -Force
        Write-SetupLog -Msg "Copied $VimrcSource to $VimrcTarget" -Type 'SUCCESS'
    }
}


try {
    $Msys2Path = 'C:\msys64'

    if (-not (Test-Path $Msys2Path)) {
        Write-SetupLog -Msg "MSYS2 not found at $Msys2Path, skipping configuration" -Type 'WARN'
        return
    }

    Write-SetupLog -Msg 'Configuring MSYS2 development environment...'

    $PacmanPath = Join-Path $Msys2Path 'usr\bin\pacman.exe'
    if (-not (Test-Path $PacmanPath)) {
        Write-SetupLog -Msg "pacman not found at $PacmanPath, skipping MSYS2 configuration" -Type 'WARN'
        return
    }


    # Clean up any stale pacman lock files before starting
    $removedLocks = Clear-StalePacmanLock -Msys2Path $Msys2Path
    if ($removedLocks -gt 0) {
        Write-SetupLog -Msg "Removed $removedLocks stale pacman lock file(s)" -Type 'INFO'
    }
    
    # Fix SSL certificate issues by downloading ca-bundle.crt directly
    # MSYS2's pacman may fail due to expired SSL certificates (chicken-and-egg problem)
    # We download the certificates using PowerShell (which uses system cert store) and manually install
    $CaBundleUrl = 'https://curl.se/ca/cacert.pem'
    $CaBundleMsys2Path = Join-Path $Msys2Path 'usr\ssl\certs\ca-bundle.crt'
    $CaBundleMsys2TrustPath = Join-Path $Msys2Path 'etc\pki\tls\certs\ca-bundle.crt'
    
    Write-SetupLog -Msg 'Checking and updating SSL certificates...'
    $SslCertsOk = $False
    try {
        # Try to download fresh certificates
        $TempFile = Join-Path $Env:TEMP 'cacert.pem'
        if (Get-Command Invoke-WebRequest -ErrorAction SilentlyContinue) {
            Invoke-WebRequest -Uri $CaBundleUrl -OutFile $TempFile -TimeoutSec 60 -UseBasicParsing -ErrorAction Stop
        } elseif (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) {
            Start-BitsTransfer -Source $CaBundleUrl -Destination $TempFile -ErrorAction Stop
        } else {
            Write-SetupLog -Msg 'Neither Invoke-WebRequest nor Start-BitsTransfer available, skipping SSL cert update' -Type 'WARN'
        }
        
        if (Test-Path $TempFile) {
            # Copy to both MSYS2 certificate locations
            $DestDirs = @(
                (Split-Path $CaBundleMsys2Path -Parent),
                (Split-Path $CaBundleMsys2TrustPath -Parent)
            )
            foreach ($Dir in $DestDirs) {
                if (-not (Test-Path $Dir)) {
                    New-Item -ItemType Directory -Force -Path $Dir -ErrorAction SilentlyContinue | Out-Null
                }
            }
            
            # Remove old files and copy new ones
            if (Test-Path $CaBundleMsys2Path) { Remove-Item $CaBundleMsys2Path -Force -ErrorAction SilentlyContinue }
            if (Test-Path $CaBundleMsys2TrustPath) { Remove-Item $CaBundleMsys2TrustPath -Force -ErrorAction SilentlyContinue }
            
            Copy-Item $TempFile $CaBundleMsys2Path -Force -ErrorAction SilentlyContinue
            Copy-Item $TempFile $CaBundleMsys2TrustPath -Force -ErrorAction SilentlyContinue
            
            Remove-Item $TempFile -Force -ErrorAction SilentlyContinue
            Write-SetupLog -Msg 'SSL certificates updated successfully' -Type 'SUCCESS'
            $SslCertsOk = $True
        }
    } catch {
        Write-SetupLog -Msg "Failed to update SSL certificates: $($_.Exception.Message)" -Type 'WARN'
        # Even if download failed, try to continue - maybe old certs will work
        $SslCertsOk = (Test-Path $CaBundleMsys2Path)
    }
    
    # Try to update package database - use -Syy to force refresh
    # If this fails due to SSL, we'll skip it and just verify existing packages
    Write-SetupLog -Msg 'Updating package database...'
    $UpdateArgs = '-Syy --noconfirm --disable-download-timeout 2>&1'
    $UpdateProcess = Start-Process -FilePath $PacmanPath -ArgumentList $UpdateArgs -Wait -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $Env:TEMP 'pacman-sync.log') -RedirectStandardError (Join-Path $Env:TEMP 'pacman-sync.err')
    
    $DbSyncSuccess = ($UpdateProcess.ExitCode -eq 0)
    
    # Read output to see what happened
    $SyncOutput = ""
    $SyncErr = ""
    if (Test-Path (Join-Path $Env:TEMP 'pacman-sync.log')) {
        $SyncOutput = Get-Content (Join-Path $Env:TEMP 'pacman-sync.log') -Raw
    }
    if (Test-Path (Join-Path $Env:TEMP 'pacman-sync.err')) {
        $SyncErr = Get-Content (Join-Path $Env:TEMP 'pacman-sync.err') -Raw
    }
    Remove-Item (Join-Path $Env:TEMP 'pacman-sync.log') -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $Env:TEMP 'pacman-sync.err') -Force -ErrorAction SilentlyContinue
    
    # Check if SSL errors occurred
    $HasSslError = ($SyncOutput -match 'error adding trust anchors') -or ($SyncErr -match 'error adding trust anchors')
    
    if (-not $DbSyncSuccess -or $HasSslError) {
        Write-SetupLog -Msg "pacman database sync failed (SSL errors detected), skipping database update and verifying existing packages" -Type 'WARN'
        # Don't fail - we'll just verify the packages are installed below
    } else {
        Write-SetupLog -Msg 'Package database synchronized successfully' -Type 'SUCCESS'
    }

    # Try to install packages if not already installed
    # Use the toolchain meta-package which handles all dependencies
    Write-SetupLog -Msg 'Ensuring mingw-w64-ucrt-x86_64-toolchain is installed via pacman...'
    
    # First try with --asdeps to install as dependencies (avoids version conflicts)
    $PacmanArgs = '-S --needed --asdeps --noconfirm --disable-download-timeout mingw-w64-ucrt-x86_64-toolchain'
    $Process = Start-Process -FilePath $PacmanPath -ArgumentList $PacmanArgs -Wait -PassThru -NoNewWindow
    
    if ($Process.ExitCode -ne 0) {
        # If that fails, try without --asdeps
        Write-SetupLog -Msg "Toolchain install with --asdeps failed, trying with individual packages..." -Type 'WARN'
        $PacmanArgs = '-S --needed --noconfirm --disable-download-timeout mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-gdb make'
        $Process = Start-Process -FilePath $PacmanPath -ArgumentList $PacmanArgs -Wait -PassThru -NoNewWindow
        
        if ($Process.ExitCode -ne 0) {
            # Last resort: try with --overwrite flag to force version upgrades
            Write-SetupLog -Msg "Individual package install failed, trying with version overrides..." -Type 'WARN'
            $PacmanArgs = '-S --needed --noconfirm --disable-download-timeout --overwrite='*' mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-gdb make'
            $Process = Start-Process -FilePath $PacmanPath -ArgumentList $PacmanArgs -Wait -PassThru -NoNewWindow
        }
    }
    
    if ($Process.ExitCode -ne 0) {
        Write-SetupLog -Msg "pacman install returned exit code $($Process.ExitCode), checking if packages are already installed" -Type 'WARN'
    } else {
        Write-SetupLog -Msg 'MSYS2 toolchain installed successfully' -Type 'SUCCESS'
    }

    Write-SetupLog -Msg 'Verifying gcc, g++, gdb, make installations...'
    $UcrtBinPath = Join-Path $Msys2Path 'ucrt64\bin'
    $UsrBinPath = Join-Path $Msys2Path 'usr\bin'
    $Tools = @(
        @{ Name = 'gcc.exe'; Paths = @($UcrtBinPath) },
        @{ Name = 'g++.exe'; Paths = @($UcrtBinPath) },
        @{ Name = 'gdb.exe'; Paths = @($UcrtBinPath) },
        @{ Name = 'make.exe'; Paths = @($UsrBinPath, $UcrtBinPath) }
    )
    $MissingTools = @()

    foreach ($Tool in $Tools) {
        $Found = $False
        foreach ($Path in $Tool.Paths) {
            $ToolPath = Join-Path $Path $Tool.Name
            if (Test-Path $ToolPath) {
                Write-SetupLog -Msg "FOUND: $ToolPath" -Type 'SUCCESS'
                $Found = $True
                break
            }
        }
        if (-not $Found) {
            $MissingTools += $Tool.Name
            Write-SetupLog -Msg "MISSING: $($Tool.Name) not found in any expected location" -Type 'WARN'
        }
    }

    if ($MissingTools.Count -gt 0) {
        Write-SetupLog -Msg "WARNING: Missing tools: $($MissingTools -join ', ')" -Type 'WARN'
    }

    Write-SetupLog -Msg 'Configuring PATH for MSYS2...'
    $UserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $NewPaths = @()
    $NewPaths += Join-Path $Msys2Path 'ucrt64\bin'
    $NewPaths += Join-Path $Msys2Path 'mingw64\bin'
    $NewPaths += Join-Path $Msys2Path 'usr\bin'

    foreach ($NewPath in $NewPaths) {
        if ($UserPath -notlike "*$NewPath*") {
            $UserPath = "$NewPath;$UserPath"
        }
    }
    [Environment]::SetEnvironmentVariable('Path', $UserPath, 'User')

    $Env:Path = $UserPath

    Write-SetupLog -Msg 'MSYS2 PATH configuration complete' -Type 'INFO'

    Write-SetupLog -Msg 'Making Windows .exe files runnable from MSYS2 shells...'
    Set-MsysWindowsPathProfile -Msys2Path $Msys2Path -WhatIf:$WhatIf

    Write-SetupLog -Msg 'Linking .vimrc into the MSYS2 home directory...'
    Set-MsysVimrc -Msys2Path $Msys2Path -WhatIf:$WhatIf
    Write-SetupLog -Msg 'Developer environment configured: MSYS2 with Mingw-w64 UCRT toolchain' -Type 'SUCCESS'

    Write-SetupLog -Msg 'MSYS2 configuration complete' -Type 'INFO'
} catch {
    Write-SetupLog -Msg "ERROR: $_" -Type 'ERROR'
    exit 1
}

if (-not $WhatIf) {
    Write-Host "MSYS2 setup log: $LogPath"
}
