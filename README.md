<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/wordmark-dark.svg"><img src="Assets/Brand/wordmark.svg" width="310" alt="NodeNook"></picture></p>
<p align="center"><strong>A native macOS workspace for Linux servers</strong></p>
<p align="center"><a href="README.zh-CN.md">简体中文</a> · <a href="#build-from-source">Build from source</a> · <a href="docs/USAGE.md">User guide</a></p>

NodeNook brings SSH, SFTP, network diagnostics, and routine Linux maintenance into one Mac app. It is built for personal developers, people learning Linux, and anyone who manages a few servers. Add a server, verify its SSH fingerprint, and see what is running before deciding what to change.

> [!IMPORTANT]
> **Important notice and responsible use**
>
> Use NodeNook only on servers and networks you own or are expressly authorized to manage. Follow applicable law and third-party terms. Do not use it for unauthorized access, network attacks, unlawful network service operation, or other unlawful activity. NodeNook is a free, open-source server management tool and supplies no server rental, network lines, proxy service, or commercial network access. Read the [full notice](DISCLAIMER.md).

NodeNook is an independent open-source project designed, developed, and maintained under the direction of [Loyel-Stone](https://github.com/Loyel-Stone).

This repository contains the curated open-source edition, starting from the v2.0.0 source snapshot. The complete earlier Git development history and engineering verification records are maintained separately. See the [development history](DEVELOPMENT.md#english) for the project's evolution, technical decisions, and verification results.

![NodeNook server overview in light appearance](docs/images/overview-light.jpg)

## What you can do

- **Organize your servers.** Keep names, notes, connection details, and verified SSH identities together. See current memory, disk, load, uptime, and health for the selected server.
- **Set up and maintain Linux.** Review a suggested initialization plan for BBR/fq, swap, time settings, and Fail2ban. Inspect SSH and firewall state, read service logs, and confirm supported changes before they run.
- **Work over SSH.** Open an interactive terminal, browse and transfer files over SFTP, run your saved commands, or open an existing management page in your browser.
- **Manage installed services.** Inspect systemd state, process information, logs, and available listener or version evidence. Recognize common installed services, inspect Docker containers and resource samples, and check Certbot certificate expiration and renewal timers when the existing permissions allow. Use the maintenance confirmation for supported service actions.
- **Diagnose a connection.** See interfaces, IPv4/IPv6 routes and listeners. Test DNS, TCP, TLS, and HTTP from the selected server. Look up public IP registration, routing, and Spamhaus DROP evidence on demand.
- **Keep configuration portable.** Export an encrypted backup of server records. Passwords and private keys stay out of the export.

The interface supports English and Simplified Chinese, light and dark appearance, and system-following or explicit app preferences.

## Inside the workspace

<table>
<tr><td><img src="docs/images/maintenance-light.jpg" alt="Linux system and SSH maintenance in light appearance"><br><strong>Maintenance</strong></td><td><img src="docs/images/applications-dark.jpg" alt="Installed systemd services in dark appearance"><br><strong>Applications</strong></td></tr>
<tr><td><img src="docs/images/terminal-light.jpg" alt="Interactive SSH terminal with synthetic command output"><br><strong>SSH terminal</strong></td><td><img src="docs/images/sftp-light.jpg" alt="SFTP browser with a synthetic directory listing"><br><strong>SFTP</strong></td></tr>
</table>

[View the Simplified Chinese overview in dark appearance](docs/images/overview-dark.jpg).

All captures show the current native interface, built from the same source with an isolated debug demonstration profile. Server values, terminal output, and file listings are synthetic; no real server or Keychain credential is connected.

## Build from source

Use a Mac with a macOS SDK and Swift 6 or newer. The first build fetches pinned public SwiftPM dependencies. No server or cloud account is needed to build.

```sh
./scripts/build-app.sh
open 'build/NodeNook Public.app'
```

This creates a locally ad-hoc signed app. The deployment target is macOS 14. Runtime checks were performed on Apple silicon with macOS 27.2.1. Intel and macOS 14 runtime compatibility remain unverified. See [build requirements, tests, and signing limits](docs/BUILDING.md).

The local arm64 review DMG uses ad-hoc signing and has no Apple notarization. A quarantined copy was opened on the tested Mac through macOS **Privacy & Security → Open Anyway**, with system protections enabled. See the [installation steps and limitations](docs/BUILDING.md#local-disk-image-for-review). No public binary release is currently published.

## Quick start

1. Choose **Add server** and enter its IP, SSH username, port, and password. The defaults are port 22 and user `root`. Use **Advanced options** for a key file or SSH Agent.
2. Fetch the SSH fingerprint and compare it with an independently trusted source, such as your hosting console. Confirm it before saving. Use a pre-unlocked SSH Agent for encrypted private keys.
3. Review the read-only system snapshot. Open **Tools** for SSH and SFTP, **Applications** for services, or **Initialize** to review a proposed setup plan. Confirm any changes and inspect the result before retrying an operation with an unknown outcome.

Remote inspection requires Linux, OpenSSH access, a verified Ed25519 host key, and Python 3 for server-side inspection. Administrative writes require root or existing noninteractive sudo. Package operations use apt on Debian/Ubuntu systems. See [using NodeNook](docs/USAGE.md).

## Data and limits

Server records stay on your Mac and saved passwords use macOS Keychain. SSH traffic goes to the server you select. On-demand IP queries go directly to the stated provider. DROP matches happen locally against a periodically fetched list, and a miss only describes that list. Service diagnostics run from the selected Linux server to a single target you specify. NodeNook has no account service or telemetry.

NodeNook recognizes supported installed third-party applications and can read status from selected services, existing HTTPS management panels, and supported clients on the selected server. Reported connectivity does not establish where traffic goes. These integrations have isolated test coverage. Compatibility across deployments and versions remains unverified. See the [application integration guide](docs/USAGE.md#existing-application-observations) for requirements and limits.

SFTP deletion and replacement ask for confirmation. Encrypted backups cover server records and exclude passwords, private keys, saved commands, panel bookmarks, and terminal output.

[Architecture](docs/ARCHITECTURE.md) · [Third-party notices and data sources](docs/THIRD-PARTY.md) · [Reproducible transport measurements](docs/PERFORMANCE.md) · [Changelog](CHANGELOG.md)

## Contributing and license

See [contributing](CONTRIBUTING.md) for bug reports and [security reporting](SECURITY.md) for sensitive findings. NodeNook is licensed under the [MIT License](LICENSE). Third-party notices are available in [the license and data inventory](docs/THIRD-PARTY.md).
