$ErrorActionPreference = 'Stop'

# Toggles komorebi management for the focused window: unmanages a window that
# komorebi is tiling, and force-manages a window komorebi ignored when it was
# first shown (WPF/.NET apps such as PDFgear).

Add-Type @'
using System;
using System.Runtime.InteropServices;
public class FocusedWindow {
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
}
'@

$hwnd = [FocusedWindow]::GetForegroundWindow().ToInt64()

$previousEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = [Text.Encoding]::UTF8

try {
    $state = komorebic state | Out-String | ConvertFrom-Json
} finally {
    [Console]::OutputEncoding = $previousEncoding
}

$managed = @()

foreach ($monitor in $state.monitors.elements) {
    foreach ($workspace in $monitor.workspaces.elements) {
        foreach ($container in $workspace.containers.elements) {
            foreach ($window in $container.windows.elements) {
                $managed += [int64]$window.hwnd
            }
        }

        foreach ($window in $workspace.floating_windows.elements) {
            $managed += [int64]$window.hwnd
        }

        if ($workspace.monocle_container) {
            foreach ($window in $workspace.monocle_container.windows.elements) {
                $managed += [int64]$window.hwnd
            }
        }

        if ($workspace.maximized_window) {
            $managed += [int64]$workspace.maximized_window.hwnd
        }
    }
}

if ($managed -contains $hwnd) {
    komorebic unmanage
} else {
    komorebic manage
}
