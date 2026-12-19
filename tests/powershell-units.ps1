# Exercises the shared helpers in SetupFunctions.ps1 against a temp directory.
# Symbolic links need a privilege this may not have, so the properties checked
# are the ones that must hold either way: never throw, never lose the original,
# and report honestly.
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("dotfiles-units-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $sandbox | Out-Null

$script:failures = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) {
        "  pass  $Name"
    } else {
        "  FAIL  $Name"
        $script:failures++
    }
}

try {
    $Script:BasePath = $sandbox
    $Script:ScriptsPath = $sandbox
    $Script:LogPath = Join-Path $sandbox 'setup.log'
    $Script:WhatIf = $false
    . (Join-Path $repoRoot 'windows/SetupFunctions.ps1')

    $shell = Get-ShellPath
    Check 'Get-ShellPath finds an executable' ([bool]$shell -and (Test-Path -LiteralPath $shell -PathType Leaf))

    # A real directory with a child, replaced by a link
    $source = Join-Path $sandbox 'source'
    New-Item -ItemType Directory -Force -Path $source | Out-Null
    Set-Content -Path (Join-Path $source 'config.jsonc') -Value 'repo-config'
    $target = Join-Path $sandbox 'target'
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    Set-Content -Path (Join-Path $target 'config.jsonc') -Value 'user-config'

    $threw = $false
    $linked = $null
    try {
        $linked = New-SetupLink -Source $source -Target $target
    } catch {
        $threw = $true
    }
    Check 'New-SetupLink does not throw when replacing a directory' (-not $threw)
    Check 'New-SetupLink reports a boolean' ($linked -is [bool])

    # A leading dot makes .backup a hidden directory on Unix, which -Recurse
    # skips without -Force. The path is split on both separators rather than
    # matched with a pattern, so it works on either platform.
    $inBackup = @(Get-ChildItem -Path $sandbox -Recurse -Force -Filter 'config.jsonc' -ErrorAction SilentlyContinue |
        Where-Object {
            (($_.FullName -split '[\\/]') -contains '.backup') -and
            (Get-Content -LiteralPath $_.FullName) -eq 'user-config'
        }).Count
    $restored = (Test-Path -LiteralPath (Join-Path $target 'config.jsonc')) -and
        ((Get-Content -LiteralPath (Join-Path $target 'config.jsonc')) -eq 'user-config')
    Check 'the original config survives the replacement (backup or restored)' (($inBackup -gt 0) -or $restored)

    # Missing source must be refused before anything moves
    $untouched = Join-Path $sandbox 'untouched'
    New-Item -ItemType Directory -Force -Path $untouched | Out-Null
    Set-Content -Path (Join-Path $untouched 'keep.txt') -Value 'keep-me'
    $threw = $false
    $linked = $null
    try {
        $linked = New-SetupLink -Source (Join-Path $sandbox 'does-not-exist') -Target $untouched
    } catch {
        $threw = $true
    }
    Check 'New-SetupLink does not throw on a missing source' (-not $threw)
    Check 'New-SetupLink returns false on a missing source' ($linked -eq $false)
    Check 'the target is left in place when the source is missing' (Test-Path -LiteralPath (Join-Path $untouched 'keep.txt'))

    $logText = if (Test-Path -LiteralPath $Script:LogPath) { Get-Content -LiteralPath $Script:LogPath -Raw } else { '' }
    Check 'failures are logged as warnings' ($logText -match 'Failed to create symlink')
} finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures -gt 0) { exit 1 }
