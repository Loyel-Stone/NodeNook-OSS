# NodeNook · Windows Edition

Native Windows desktop workbench for Linux servers, maintained in this repository alongside the macOS edition.

> **Important Notice**: Use NodeNook only on servers and networks you own or are explicitly authorized to administer. NodeNook is free, open-source software (MIT) and provides no server hosting, proxy service, or commercial access. See [../DISCLAIMER.md](../DISCLAIMER.md).

See the [repository homepage](../README.md) for the dual-platform overview, screenshots, and release downloads.

## Stack

- **Runtime**: .NET 10 (LTS), C#
- **Desktop UI**: WPF (`net10.0-windows`), neutral light/dark graphite palette, live English & Simplified Chinese switching
- **SSH / SFTP / PTY**: `Tmds.Ssh` (MIT) — pre-auth `ssh-ed25519` host key verification & pinning, password / private key / Windows OpenSSH Agent (`\\.\pipe\openssh-ssh-agent`) authentication, staged SFTP transfers with rollback-safe overwrite protection, interactive remote PTY
- **Terminal Rendering**: `Microsoft.Web.WebView2` hosting offline bundled `@xterm/xterm` & `@xterm/addon-fit` (MIT, strict CSP `connect-src 'none'`, zero external requests)
- **Credentials & Local Data**: Windows Credential Manager (`advapi32.dll`, namespace `org.nodenook.public.ssh-password`) with 5-minute in-memory session cache invalidated on lock, sleep, or edit; local records under `%LocalAppData%\NodeNookPublic` (isolated override via `NODENOOK_PUBLIC_TEST_HOME`)

## Build & Run (from `windows/`)

```powershell
# Build entire solution (Release)
dotnet build NodeNook.sln -c Release

# Run unit tests (executes Windows Credential Manager tests on Windows)
dotnet test tests/NodeNook.Tests/NodeNook.Tests.csproj -c Release

# Launch on Windows (regular mode)
dotnet run --project src/NodeNook.App/NodeNook.App.csproj

# Launch on Windows (isolated synthetic demo workspace, Atlas / Cedar)
dotnet run --project src/NodeNook.App/NodeNook.App.csproj -- --demo

# Publish self-contained packages
dotnet publish src/NodeNook.App/NodeNook.App.csproj -c Release -r win-x64 --self-contained true -o dist/win-x64
dotnet publish src/NodeNook.App/NodeNook.App.csproj -c Release -r win-arm64 --self-contained true -o dist/win-arm64
```

## Documentation

- [Windows Usage Guide](docs/USAGE.md)
- [Building, Packaging & Distribution Boundaries](docs/BUILDING.md)
- [Windows Third-Party Notices](docs/THIRD-PARTY.md) & [MIT License](LICENSE)
