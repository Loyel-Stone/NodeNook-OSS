# NodeNook Windows Edition · M2 Real Windows Verification Script
# Run inside Windows 11 ARM64 (or x64) with .NET 10 SDK and Inno Setup 6 installed.
param(
    [string]$RepoPath = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
    [string]$OutDir = "$env:TEMP\nodenook-m2-evidence"
)

$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
New-Item -ItemType Directory -Force -Path "$OutDir\screenshots" | Out-Null

Write-Host "=== Environment ==="
$arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
$osVer = [System.Environment]::OSVersion.VersionString
Write-Host "OS: $osVer | Arch: $arch"
"$osVer | Arch: $arch" | Out-File "$OutDir\env.txt" -Encoding utf8

Write-Host "`n=== 1. Native Windows dotnet test (including WindowsCredentialManager) ==="
Push-Location $RepoPath
dotnet test tests\NodeNook.Tests\NodeNook.Tests.csproj -c Release --logger "console;verbosity=normal" | Tee-Object "$OutDir\dotnet-test-windows.log"

Write-Host "`n=== 2. Verify WebView2 Runtime ==="
$wv2 = Get-ItemProperty "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}" -ErrorAction SilentlyContinue
if (-not $wv2) {
    $wv2 = Get-ItemProperty "HKCU:\Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}" -ErrorAction SilentlyContinue
}
Write-Host "WebView2 Version: $($wv2.pv)"

Write-Host "`n=== 3. Capture real Windows --demo screenshots (ARM64 native) ==="
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class WinCapture {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@

function Capture-DemoPage {
    param([string]$ExePath, [string]$Name, [string[]]$ExtraArgs)
    $allArgs = @("--demo") + $ExtraArgs
    $proc = Start-Process -FilePath $ExePath -ArgumentList $allArgs -PassThru
    try {
        for ($i = 0; $i -lt 40; $i++) {
            $proc.Refresh()
            if ($proc.MainWindowHandle -ne 0) { break }
            Start-Sleep -Milliseconds 250
        }
        Start-Sleep -Milliseconds 1200
        [WinCapture]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 300
        $rect = New-Object WinCapture+RECT
        [WinCapture]::GetWindowRect($proc.MainWindowHandle, [ref]$rect) | Out-Null
        $w = [Math]::Max(100, $rect.Right - $rect.Left)
        $h = [Math]::Max(100, $rect.Bottom - $rect.Top)
        $bmp = New-Object System.Drawing.Bitmap($w, $h)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $bmp.Size)
        $bmp.Save("$OutDir\screenshots\$Name.png", [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose()
        $bmp.Dispose()
        Write-Host "Captured $Name.png (${w}x${h})"
    } finally {
        if (-not $proc.HasExited) { $proc.CloseMainWindow() | Out-Null; Start-Sleep -Milliseconds 500 }
        if (-not $proc.HasExited) { $proc.Kill() }
    }
}

$armExe = Join-Path $RepoPath "dist\win-arm64\NodeNook.exe"
$x64Exe = Join-Path $RepoPath "dist\win-x64\NodeNook.exe"

if (Test-Path $armExe) {
    Capture-DemoPage $armExe "overview-light-en" @("--demo-lang=en", "--demo-theme=light", "--demo-page=overview")
    Capture-DemoPage $armExe "overview-dark-zh" @("--demo-lang=zh-Hans", "--demo-theme=dark", "--demo-page=overview")
    Capture-DemoPage $armExe "overview-compact-en" @("--demo-lang=en", "--demo-theme=light", "--demo-page=overview", "--demo-compact")
    Capture-DemoPage $armExe "network-dark-zh" @("--demo-lang=zh-Hans", "--demo-theme=dark", "--demo-page=network")
    Capture-DemoPage $armExe "initialize-light-zh" @("--demo-lang=zh-Hans", "--demo-theme=light", "--demo-page=initialize")
    Capture-DemoPage $armExe "maintenance-light-zh" @("--demo-lang=zh-Hans", "--demo-theme=light", "--demo-page=maintenance")
    Capture-DemoPage $armExe "applications-dark-zh" @("--demo-lang=zh-Hans", "--demo-theme=dark", "--demo-page=applications")
    Capture-DemoPage $armExe "tools-terminal-light-zh" @("--demo-lang=zh-Hans", "--demo-theme=light", "--demo-page=tools")
    Capture-DemoPage $armExe "settings-light-en" @("--demo-lang=en", "--demo-theme=light", "--demo-page=settings")
}

if (Test-Path $x64Exe) {
    Write-Host "`n=== 4. Verify x64 candidate under Windows ARM64 Prism emulation ==="
    Capture-DemoPage $x64Exe "x64-emulated-overview-light-en" @("--demo-lang=en", "--demo-theme=light", "--demo-page=overview")
}

Write-Host "`n=== 5. Build Inno Setup ARM64 & x64 Installers + Install/Launch/Uninstall Verification ==="
$iscc = "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
if (Test-Path $iscc) {
    & $iscc /DAppArch=arm64 /DSourceDir="..\dist\win-arm64" installer\NodeNook.iss
    & $iscc /DAppArch=x64 /DSourceDir="..\dist\win-x64" installer\NodeNook.iss

    $armInstaller = Join-Path $RepoPath "dist\installer\NodeNook-Setup-2.0.0-arm64.exe"
    $installDir = "$env:TEMP\nodenook-install-verify"
    if (Test-Path $installDir) { Remove-Item $installDir -Recurse -Force }
    Start-Process -FilePath $armInstaller -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/DIR=$installDir" -Wait
    if (-not (Test-Path "$installDir\NodeNook.exe")) { throw "Installed NodeNook.exe missing!" }
    Capture-DemoPage "$installDir\NodeNook.exe" "installed-arm64-smoke" @("--demo-lang=zh-Hans", "--demo-theme=light", "--demo-page=overview")
    Start-Process -FilePath "$installDir\unins000.exe" -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES" -Wait
    if (Test-Path "$installDir\NodeNook.exe") { throw "Uninstall did not remove NodeNook.exe!" }
    Write-Host "Install -> Launch -> Uninstall PASS"
} else {
    Write-Host "Inno Setup 6 not found at $iscc"
}

Pop-Location
Write-Host "`nEvidence saved to: $OutDir"
