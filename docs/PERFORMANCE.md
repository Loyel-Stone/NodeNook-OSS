# Transport performance

> **Platform scope**: The benchmark table below was measured specifically for the **macOS edition (`v2.0.0`)** on Apple silicon (macOS 27.2.1, system OpenSSH 10.5p1). Do **not** generalize these macOS numbers to Windows hardware or WAN links. See the separate [Windows edition transport note](#windows-edition-transport-note) below.

## macOS edition (`v2.0.0`, Apple silicon / macOS 27.2.1)

Run `python3 scripts/ssh-loopback.py --reference` on macOS with the command-line developer tools. The fixture starts disposable OpenSSH servers on IPv4 loopback, generates temporary keys, starts a separate SSH Agent, and tears the servers and agent down on exit. It does not use saved servers or change macOS Remote Login. The optional benchmark compares NodeNook's macOS transport with the macOS OpenSSH CLI on the same machine. Each timed command and file operation starts a new SSH connection unless marked as multiplexed.

Measured with Apple silicon, macOS 27.2.1 and system OpenSSH 10.5p1. The delayed subsystem forwards each SFTP response after 20 ms while preserving multiple packets in flight. This adds response propagation in a controlled fixture. It has no bandwidth cap, packet loss, or added SSH handshake delay. File content is synthetic. Discovery uses a pinned test host key for subsequent connections.

| Operation (macOS `v2.0.0`) | Previous median | NodeNook 2.0.0 median | OpenSSH reference |
|---|---:|---:|---:|
| Command including login | 36.6 ms | 44.2 ms | 58.2 ms cold, 7.3 ms multiplexed |
| Browse 12 files | 38.9 ms | 46.6 ms | — |
| Browse 1,200 files | 47.2 ms | 56.1 ms | — |
| 10 MiB upload, loopback | 98.8 ms | 68.3 ms | 90.0 ms |
| 10 MiB download, loopback | 95.5 ms | 70.1 ms | 109.2 ms |
| 100 MiB upload, loopback | 596.4 ms | 260.4 ms | 323.2 ms |
| 100 MiB download, loopback | 575.8 ms | 270.5 ms | 348.1 ms |
| 10 MiB upload, delayed responses | 8,128.1 ms | 501.3 ms | 362.1 ms |
| 10 MiB download, delayed responses | 8,130.1 ms | 558.0 ms | 553.9 ms |

Each median uses three samples. The NodeNook measurements include temporary-file staging and promotion. A separate verification read checks downloaded bytes after timing. The OpenSSH CLI writes fixtures directly. These measurements do not establish WAN throughput or relative third-party client performance.

NodeNook's macOS transport pipelines up to 32 SFTP operations, at most 1 MiB of transfer payload per file window. It drains acknowledgements before closing an upload and promotes the staging file only after successful writes. Downloads assemble data by request ID and fill short reads before writing later ranges. Terminal and command transport continue to use the system OpenSSH client with per-operation pinned host identity. A repeated Applications refresh can reuse its server's successful network inventory from the last 30 seconds. An explicit Network refresh always gets new evidence.

One macOS loopback PTY run captured all 3,000 ANSI lines in about 73 ms, including SSH startup and PTY output handling. The timing excludes SwiftTerm painting. Application launch and GUI resource usage need separate measurements.

## Windows edition transport note (`windows-v2.0.0`, `Tmds.Ssh`)

The Windows edition uses `Tmds.Ssh` (`0.90.1`, MIT) for SSH, pipelined/asynchronous SFTP with temporary-file staging (`.nodenook-upload-*`), and remote PTY sessions.

- **Controlled cross-platform loopback check (measured on Apple silicon macOS with `windows/scripts/run-loopback-tests.py`, OpenSSH loopback + 20 ms delayed subsystem)**: 10 MiB direct loopback upload `52.2 ms` / download `37.8 ms`; 10 MiB with 20 ms per-response delay upload `384.2 ms` / download `315.2 ms` (SHA-256 verified, including staging and promotion).
- **Windows-native SFTP throughput benchmark**: **Not yet benchmarked on physical Windows hardware.** Native Windows 11 25H2 ARM64 CI verification confirmed functional SFTP lifecycle correctness and mid-transfer overwrite-interruption recovery, but did not measure physical-machine WAN or high-volume SFTP throughput.
