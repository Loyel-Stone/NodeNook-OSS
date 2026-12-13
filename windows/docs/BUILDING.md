# Building, Packaging, and Distribution Boundaries (Windows Edition)

## Requirements

- **.NET 10 SDK (LTS)** (Windows or macOS/Linux for cross-compilation)
- **Windows 11 (x64 or ARM64)** for native UI execution, Windows Credential Manager verification, WebView2 runtime testing, and Inno Setup packaging
- **Microsoft Edge WebView2 Runtime** (pre-installed on Windows 11; required only for the interactive terminal pane)
- **Inno Setup 6** (optional, required only to compile `installer\NodeNook.iss`)

## Build, Test, and Publish

```powershell
# Build entire solution (Release)
dotnet build NodeNook.sln -c Release

# Run unit tests (executes Windows Credential Manager tests on Windows)
dotnet test tests\NodeNook.Tests\NodeNook.Tests.csproj -c Release

# Publish self-contained binaries
dotnet publish src\NodeNook.App\NodeNook.App.csproj -c Release -r win-arm64 --self-contained true -o dist\win-arm64
dotnet publish src\NodeNook.App\NodeNook.App.csproj -c Release -r win-x64 --self-contained true -o dist\win-x64

# Compile Inno Setup installers on Windows
& "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" /DAppArch=arm64 /DSourceDir="..\dist\win-arm64" installer\NodeNook.iss
& "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" /DAppArch=x64 /DSourceDir="..\dist\win-x64" installer\NodeNook.iss
```

## Windows Distribution Limitations & Signing Notice

- **Unsigned Binaries & SmartScreen**: Published `windows-v2.0.0` installers and portable ZIP archives are **not Authenticode-signed** with a commercial EV/OV code-signing certificate. Windows Defender SmartScreen may display an "Unknown publisher" prompt on first launch; users must verify `SHA256SUMS.txt` and explicitly allow execution or build from source.
- **Per-User Installation**: The Inno Setup script defaults to `PrivilegesRequired=lowest` (per-user install without requiring UAC elevation).
- **Architecture Verification Boundary**:
  - `win-arm64` native execution (verified via automated Windows 11 25H2 ARM64 CI), `win-x64` Prism emulation on Windows 11 ARM64, Windows Server 2025 x64 CI execution, and native `win-x64` physical Windows PC interactive execution are tracked separately.
  - Cross-compilation, CI runners, or Prism emulation on ARM64 are never counted as physical x64 PC interactive acceptance.
- **Data Isolation**: Local records reside in `%LocalAppData%\NodeNookPublic`; credentials use Windows Credential Manager namespace `org.nodenook.public.ssh-password`. Passing `NODENOOK_PUBLIC_TEST_HOME` isolates data directories for testing; passing `--demo` launches an isolated synthetic workspace (Atlas / Cedar) with zero network or Credential Manager access.

---

## 中文构建与分发限制说明

- **未签名与 SmartScreen 提示**：公开发行的 `windows-v2.0.0` 安装包与便携版**未购买商业代码签名证书**，首次在 Windows 运行可能触发 SmartScreen 未知发布者提示；建议核对 `SHA256SUMS.txt` 校验值或直接从源码构建。
- **安装权限**：默认采用每用户安装（`PrivilegesRequired=lowest`），无需强制管理员权限。
- **WebView2 依赖**：Windows 11 默认内置 Edge WebView2 Runtime；仅「工具 → 终端」依赖 WebView2，缺失时其他功能仍可正常使用并显示明确提示。
- **架构验证边界**：`win-arm64` 云端原生运行、Windows 11 ARM64 下的 `win-x64` Prism 仿真运行、Windows Server 2025 x64 CI 运行，以及真实 `win-x64` 物理 Windows 电脑人工交互运行严格分别记账，互不替代。
