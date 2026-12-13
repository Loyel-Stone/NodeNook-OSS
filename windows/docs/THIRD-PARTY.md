# Third-Party Components and Data Sources (NodeNook Windows Edition)

## Bundled / Referenced Open-Source Components

- **.NET 10 Runtime & WPF** — MIT License (Microsoft)
- **Tmds.Ssh 0.90.1** — MIT License (Tom Deseyn) — SSH, SFTP, SSH Agent (`\\.\pipe\openssh-ssh-agent`), and PTY client transport (transitive dependency: `BouncyCastle.Cryptography`, BouncyCastle / MIT-style license)
- **Microsoft.Web.WebView2** — Microsoft WebView2 SDK License (free redistribution) — hosts the offline terminal pane
- **@xterm/xterm & @xterm/addon-fit** — MIT License — bundled offline under `src/NodeNook.App/Assets/Terminal/` with [upstream LICENSE](../src/NodeNook.App/Assets/Terminal/LICENSE) (no CDN or external requests)
- **Inno Setup 6** — Inno Setup License (Modified BSD) — Windows installer build script (`installer/NodeNook.iss`)

## On-Demand Public Data Sources

Identical to macOS NodeNook v2.0.0 (`bfe5003`):
- **IANA RDAP Bootstrap** (`data.iana.org`) and admitted RIR RDAP endpoints (ARIN, RIPE NCC, APNIC, AFRINIC; LACNIC remains fail-closed)
- **RIPEstat** (`stat.ripe.net`) — Network Info and Prefix Overview (session-only, 5-minute TTL)
- **The Spamhaus Project DROP** (`www.spamhaus.org/drop/drop_v4.json`, `drop_v6.json`) — user-initiated download with durable 24-hour per-family throttle and local matching
- **3X-UI HTTPS Monitor** — user-supplied HTTPS URL + transient Monitor token, read-only, redirects blocked
- **Cloudflare WARP** — read-only inspection of already installed Linux client over SSH

NodeNook operates no cloud backend, account system, or telemetry.
