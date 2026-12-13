<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/wordmark-dark.svg"><img src="Assets/Brand/wordmark.svg" width="310" alt="NodeNook"></picture></p>
<p align="center"><strong>A native macOS &amp; Windows workspace for Linux servers</strong></p>
<p align="center"><a href="README.zh-CN.md">简体中文</a> · <a href="#downloads--releases">Downloads</a> · <a href="#build-from-source">Build from source</a> · <a href="docs/USAGE.md">User guide</a></p>
<p align="center"><strong>Download:</strong> <a href="https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/v2.0.0">macOS (v2.0.0 · Apple silicon DMG)</a> · <a href="https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/windows-v2.0.0">Windows (windows-v2.0.0 · x64 / ARM64)</a></p>

NodeNook brings SSH, SFTP, network diagnostics, and routine Linux maintenance into one native desktop app for **macOS** (SwiftUI / AppKit) and **Windows** (C# / WPF / .NET 10). It is built for personal developers, people learning Linux, and anyone who manages a few servers. Add a server, verify its SSH fingerprint, and see what is running before deciding what to change.

> [!IMPORTANT]
> **Important notice and responsible use**
>
> Use NodeNook only on servers and networks you own or are expressly authorized to manage. Follow applicable law and third-party terms. Do not use it for unauthorized access, network attacks, unlawful network service operation, or other unlawful activity. NodeNook is a free, open-source server management tool and supplies no server rental, network lines, proxy service, or commercial network access. Read the [full notice](DISCLAIMER.md).

NodeNook is an independent open-source project designed, developed, and maintained under the direction of [Loyel-Stone](https://github.com/Loyel-Stone).

This repository hosts the curated open-source editions for both platforms: the macOS edition at the repository root (starting from `v2.0.0`) and the native Windows edition under [`windows/`](windows/) (starting from `windows-v2.0.0`). Earlier private development histories and internal engineering records are maintained separately. See the [development history](DEVELOPMENT.md#english) for the project's evolution, technical decisions, and verification results.

![NodeNook server overview in light appearance (macOS)](docs/images/overview-light.jpg)

## What you can do

- **Organize your servers.** Keep names, notes, connection details, and verified SSH identities together. See current memory, disk, load, uptime, and health for the selected server.
- **Set up and maintain Linux.** Review a suggested initialization plan for BBR/fq, swap, time settings, and Fail2ban. Inspect SSH and firewall state, read service logs, and confirm supported changes before they run.
- **Work over SSH.** Open an interactive terminal, browse and transfer files over SFTP, run your saved commands, or open an existing management page in your browser.
- **Manage installed services.** Inspect systemd state, process information, logs, and available listener or version evidence. Recognize common installed services, inspect Docker containers and resource samples, and check Certbot certificate expiration and renewal timers when the existing permissions allow. Use the maintenance confirmation for supported service actions.
- **Diagnose a connection.** See interfaces, IPv4/IPv6 routes and listeners. Test DNS, TCP, TLS, and HTTP from the selected server. Look up public IP registration, routing, and Spamhaus DROP evidence on demand.
- **Keep configuration portable.** Export an encrypted backup of server records. Passwords and private keys stay out of the export.

Both editions support English and Simplified Chinese, light and dark graphite appearance, and system-following or explicit app preferences.

## Inside the workspace

### macOS Edition

<table>
<tr><td><img src="docs/images/maintenance-light.jpg" alt="macOS Linux system and SSH maintenance in light appearance"><br><strong>Maintenance (macOS)</strong></td><td><img src="docs/images/applications-dark.jpg" alt="macOS installed systemd services in dark appearance"><br><strong>Applications (macOS)</strong></td></tr>
<tr><td><img src="docs/images/terminal-light.jpg" alt="macOS interactive SSH terminal with synthetic command output"><br><strong>SSH terminal (macOS)</strong></td><td><img src="docs/images/sftp-light.jpg" alt="macOS SFTP browser with a synthetic directory listing"><br><strong>SFTP (macOS)</strong></td></tr>
</table>

[View the macOS Simplified Chinese overview in dark appearance](docs/images/overview-dark.jpg).

### Windows Edition

<table>
<tr><td><img src="docs/images/windows/overview-light.png" alt="Windows server overview in light appearance"><br><strong>Overview (Windows 11 ARM64)</strong></td><td><img src="docs/images/windows/network-dark.png" alt="Windows network inventory in dark appearance"><br><strong>Network (Windows 11 ARM64)</strong></td></tr>
<tr><td><img src="docs/images/windows/terminal-light.png" alt="Windows interactive SSH terminal powered by WebView2 and offline xterm.js"><br><strong>SSH terminal (Windows 11 ARM64)</strong></td><td><img src="docs/images/windows/sftp-light.png" alt="Windows SFTP file browser with synthetic directory listing"><br><strong>SFTP (Windows 11 ARM64)</strong></td></tr>
</table>

Additional Windows captures: [Dark Chinese overview](docs/images/windows/overview-dark.png) · [Maintenance](docs/images/windows/maintenance-light.png) · [Applications](docs/images/windows/applications-dark.png).

All macOS and Windows captures show the current native interfaces built from the repository source with an isolated synthetic demonstration profile. Server values, terminal output, and file listings are synthetic; no real server, Keychain, or Windows Credential Manager entry is connected.

## Downloads & Releases

| Platform | Release Tag | Distribution | System Requirements |
| --- | --- | --- | --- |
| **macOS (Apple silicon)** | [`v2.0.0`](https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/v2.0.0) | `NodeNook-2.0.0-arm64.dmg` + `.sha256` (ad-hoc signed, not Apple-notarized), or build from source with Swift 6 | macOS 14+ deployment target (runtime verified on Apple silicon; Intel & macOS 14 runtime unverified) |
| **Windows (x64 / ARM64)** | [`windows-v2.0.0`](https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/windows-v2.0.0) | Inno Setup installers (`-x64.exe`, `-arm64.exe`), self-contained portable ZIPs, `SHA256SUMS.txt` | Windows 11 (x64 or ARM64); Microsoft Edge WebView2 Runtime (pre-installed on Windows 11; required only for **Tools → Terminal**) |

> [!NOTE]
> **Signing & verification boundaries**:
> - **macOS (`v2.0.0`)**: `NodeNook-2.0.0-arm64.dmg` uses ad-hoc signing without a Developer ID signature or Apple notarization. Verify `NodeNook-2.0.0-arm64.dmg.sha256` and follow the single-app **Privacy & Security → Open Anyway** steps in [macOS installation & signing limits](docs/BUILDING.md#disk-image-installation-and-limits) without disabling Gatekeeper or SIP.
> - **Windows (`windows-v2.0.0`)**: Installers and portable archives are **not Authenticode-signed** with a commercial code-signing certificate; Windows Defender SmartScreen may show an "Unknown publisher" prompt on first launch. Verify `SHA256SUMS.txt` before running, or build locally from `windows/`. Automated CI verification covers Windows Server 2025 x64 and Windows 11 25H2 ARM64 (including ARM64 Prism x64 emulation, native Windows Credential Manager, Windows OpenSSH Agent named pipe, SFTP, and Edge WebView2 offline `xterm.js`); physical-PC manual desktop interaction, physical high-DPI feel, and physical keyboard/IME checks remain unverified.

## Build from source

### macOS

Use a Mac with a macOS SDK and Swift 6 or newer. The first build fetches pinned public SwiftPM dependencies. No server or cloud account is needed to build.

```sh
./scripts/build-app.sh
open 'build/NodeNook Public.app'
```

This creates a locally ad-hoc signed app. The deployment target is macOS 14. Runtime checks were performed on Apple silicon with macOS 27.2.1. Intel and macOS 14 runtime compatibility remain unverified. See [macOS build requirements, tests, and signing limits](docs/BUILDING.md).

### Windows

Use Windows 11 (x64 or ARM64) with the [.NET 10 SDK (LTS)](https://dotnet.microsoft.com/download/dotnet/10.0) (optional: Inno Setup 6 to compile `windows/installer/NodeNook.iss`).

```powershell
cd windows
dotnet build NodeNook.sln -c Release
dotnet test tests/NodeNook.Tests/NodeNook.Tests.csproj -c Release
dotnet run --project src/NodeNook.App/NodeNook.App.csproj
```

To inspect the UI without connecting any server or Windows Credential Manager entry, launch with `-- --demo`. See [`windows/README.md`](windows/README.md) and [Windows build, packaging, and distribution boundaries](windows/docs/BUILDING.md).

## Quick start

1. Choose **Add server** and enter its IP, SSH username, port, and password. The defaults are port 22 and user `root`. Use **Advanced options** for a key file or SSH Agent.
2. Fetch the SSH fingerprint and compare it with an independently trusted source, such as your hosting console. Confirm it before saving. Use a pre-unlocked SSH Agent (macOS `ssh-agent` or Windows OpenSSH Authentication Agent `ssh-agent`) for encrypted private keys.
3. Review the read-only system snapshot. Open **Tools** for SSH and SFTP, **Applications** for services, or **Initialize** to review a proposed setup plan. Confirm any changes and inspect the result before retrying an operation with an unknown outcome.

Remote inspection requires Linux, OpenSSH access, a verified Ed25519 host key, and Python 3 for server-side inspection. Administrative writes require root or existing noninteractive sudo. Package operations use apt on Debian/Ubuntu systems. See [macOS usage guide](docs/USAGE.md) and [Windows usage guide](windows/docs/USAGE.md).

## Data and limits

Server records stay on your local machine; saved passwords use **macOS Keychain** on macOS and **Windows Credential Manager** (`advapi32.dll`, `%LocalAppData%\NodeNookPublic` for local JSON records) on Windows. SSH traffic goes to the server you select. On-demand IP queries go directly to the stated provider. DROP matches happen locally against a periodically fetched list, and a miss only describes that list. Service diagnostics run from the selected Linux server to a single target you specify. NodeNook has no account service or telemetry.

NodeNook recognizes supported installed third-party applications and can read status from selected services, existing HTTPS management panels, and supported clients on the selected server. Reported connectivity does not establish where traffic goes. These integrations have isolated test coverage. Compatibility across deployments and versions remains unverified. See the [application integration guide](docs/USAGE.md#existing-application-observations) for requirements and limits.

SFTP deletion and replacement ask for confirmation. Encrypted backups cover server records and exclude passwords, private keys, saved commands, panel bookmarks, and terminal output.

[Architecture](docs/ARCHITECTURE.md) · [Third-party notices and data sources](docs/THIRD-PARTY.md) · [Reproducible transport measurements](docs/PERFORMANCE.md) · [Changelog](CHANGELOG.md)

## Contributing and license

See [contributing](CONTRIBUTING.md) for bug reports and [security reporting](SECURITY.md) for sensitive findings. NodeNook is licensed under the [MIT License](LICENSE). Third-party notices are available in [the license and data inventory](docs/THIRD-PARTY.md) and [`windows/docs/THIRD-PARTY.md`](windows/docs/THIRD-PARTY.md).
