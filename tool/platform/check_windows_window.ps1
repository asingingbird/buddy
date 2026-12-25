# Runs against a built Buddy.exe. Requires an interactive Windows desktop.
param([Parameter(Mandatory=$true)][string]$BuddyExe)
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path $BuddyExe).Path
if (Get-Process buddy -ErrorAction SilentlyContinue) {
  throw 'Close existing Buddy windows before running this check.'
}
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class BuddyWindowCheck {
  [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct MinMaxInfo {
    public Point Reserved, MaxSize, MaxPosition, MinTrackSize, MaxTrackSize;
  }
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr window);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr window, int index);
  [DllImport("user32.dll")] public static extern bool AdjustWindowRectExForDpi(ref Rect rect, uint style, bool menu, uint extendedStyle, uint dpi);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wparam, ref MinMaxInfo info);
}
'@
function Wait-WindowState([scriptblock]$Predicate, [string]$Failure) {
  $deadline = [DateTime]::UtcNow.AddSeconds(15)
  while (-not (& $Predicate)) {
    if ([DateTime]::UtcNow -gt $deadline) { throw $Failure }
    Start-Sleep -Milliseconds 50
  }
}
$primary = Start-Process $exe -PassThru
try {
  Wait-WindowState { $primary.Refresh(); $primary.MainWindowHandle -ne [IntPtr]::Zero } 'Buddy did not create a window.'
  $window = $primary.MainWindowHandle
  $dpi = [BuddyWindowCheck]::GetDpiForWindow($window)
  if ($dpi -eq 0) { throw 'Could not read window DPI.' }
  $expected = New-Object BuddyWindowCheck+Rect
  $expected.Right = [int](360 * $dpi / 96)
  $expected.Bottom = [int](480 * $dpi / 96)
  $style = [uint32]([BuddyWindowCheck]::GetWindowLong($window, -16) -band 0xffffffffL)
  $extended = [uint32]([BuddyWindowCheck]::GetWindowLong($window, -20) -band 0xffffffffL)
  if (-not [BuddyWindowCheck]::AdjustWindowRectExForDpi([ref]$expected, $style, $false, $extended, $dpi)) {
    throw 'Could not calculate the DPI-adjusted window frame.'
  }
  $minimum = New-Object BuddyWindowCheck+MinMaxInfo
  [void][BuddyWindowCheck]::SendMessage($window, 0x24, [IntPtr]::Zero, [ref]$minimum)
  if ($minimum.MinTrackSize.X -ne ($expected.Right - $expected.Left) -or
      $minimum.MinTrackSize.Y -ne ($expected.Bottom - $expected.Top)) {
    throw "Minimum client content is not 360x480 logical pixels at DPI $dpi."
  }
  [void][BuddyWindowCheck]::ShowWindow($window, 3) # maximize
  Wait-WindowState { [BuddyWindowCheck]::IsZoomed($window) } 'Window did not maximize.'
  $secondary = Start-Process $exe -PassThru
  if (-not $secondary.WaitForExit(15000)) { throw 'Second instance did not exit.' }
  if (-not [BuddyWindowCheck]::IsZoomed($window)) { throw 'Second launch un-maximized Buddy.' }
  [void][BuddyWindowCheck]::ShowWindow($window, 6) # minimize
  Wait-WindowState { [BuddyWindowCheck]::IsIconic($window) } 'Window did not minimize.'
  $secondary = Start-Process $exe -PassThru
  if (-not $secondary.WaitForExit(15000)) { throw 'Second instance did not exit.' }
  Wait-WindowState { -not [BuddyWindowCheck]::IsIconic($window) } 'Second launch did not reveal minimized Buddy.'
  Write-Output "Window regressions passed at DPI $dpi; repeat on 100%, 150% and 200% monitors."
} finally {
  $primary.Refresh()
  if (-not $primary.HasExited) { [void]$primary.CloseMainWindow() }
}
