# Architecture

NodeNook maintains two independent native desktop clients in one repository — **macOS** at the repository root (`Sources/`) and **Windows** under `windows/` (`windows/src/`) — sharing the same product model, fixed Linux inspection/maintenance Python programs, bilingual vocabulary, and safety boundaries without a cross-platform UI abstraction layer.

## macOS edition (`Sources/`)

| Layer | Responsibility |
| --- | --- |
| `NodeNook` | SwiftUI workspace, AppKit terminal rendering with SwiftTerm, localization, and confirmation flows |
| `NodeNookCore` | Local server records, Keychain credential access, command planning, SSH/SFTP, response parsing, diagnostics, and encrypted backups |
| `NodeNookAskpass` | Bundled helper for a narrowly scoped credential handoff to the matching OpenSSH child process |

SSH uses the system OpenSSH client on macOS with a verified `ssh-ed25519` host-key pin. Passwords are read from macOS Keychain and handed to the child over a local, one-use channel. Recent authorized credentials can be reused in process for up to five minutes while the keychain remains unlocked; lock, sleep, session changes, and credential edits invalidate reuse.

## Windows edition (`windows/src/`)

| Layer | Responsibility |
| --- | --- |
| `NodeNook.App` | WPF (`net10.0-windows`) workspace, light/dark graphite themes, live EN/zh-Hans switching, confirmation dialogs, and Microsoft Edge WebView2 hosting offline `@xterm/xterm` & `@xterm/addon-fit` (CSP `connect-src 'none'`) |
| `NodeNook.Core` | Local server records (`%LocalAppData%\NodeNookPublic`), Windows Credential Manager (`advapi32.dll`), command planning, `Tmds.Ssh` SSH/SFTP/PTY transport, response parsing, network/application parsers, and PBKDF2-HMAC-SHA256 + AES-256-GCM encrypted backups |

SSH, SFTP, and PTY connections use `Tmds.Ssh` (`0.90.1`, MIT) with pre-auth `ssh-ed25519` host-key pinning and native Windows OpenSSH Authentication Agent named-pipe support (`\\.\pipe\openssh-ssh-agent`). Saved passwords use Windows Credential Manager (`org.nodenook.public.ssh-password:server-{id}`) with a 5-minute in-memory session cache cleared on Windows `SessionSwitch` (lock/logoff), `PowerModeChanged` (suspend), and credential edits.

## Shared server-side & public data layers

| Layer | Responsibility |
| --- | --- |
| Linux maintenance and diagnostics | Fixed, bounded Python 3 programs (`maintenance.py`, `network_diagnostics.py`, `application_inventory.py`) executed over SSH using tools available on the selected Linux host |
| Public data adapters | On-demand IP registry (IANA RDAP / ARIN / RIPE / APNIC / AFRINIC; LACNIC fail-closed), RIPEstat routing queries, and local Spamhaus DROP list matching with a 24-hour per-family fetch throttle |

On both platforms, terminal, SFTP, and inspection use separately managed SSH connections. SFTP uploads stage data to temporary files before promoting to the final destination so interrupted transfers do not corrupt existing files. Server-changing workflows preserve separate authorization, receipt, and state readback; an interrupted write reports an unknown outcome rather than blindly retrying.

Public IP providers and authorized remote destinations are contacted directly. See the [data inventory](THIRD-PARTY.md) for destination, scope, and retention. The project does not run a cloud backend.
