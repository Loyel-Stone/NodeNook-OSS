# Architecture

| Layer | Responsibility |
| --- | --- |
| `NodeNook` | SwiftUI workspace, AppKit terminal rendering with SwiftTerm, localization, and confirmation flows |
| `NodeNookCore` | Local server records, credential access, command planning, SSH/SFTP, response parsing, diagnostics and encrypted backups |
| `NodeNookAskpass` | Bundled helper for a narrowly scoped credential handoff to the matching OpenSSH child process |
| Linux maintenance and diagnostics | Bounded Python programs using tools available on the selected host |
| Public data adapters | On-demand IP registry/routing queries and local DROP list matching |

SSH uses the OpenSSH client on macOS with a verified host-key pin. Passwords are read from Keychain and handed to the child over a local, one-use channel. Recent authorized credentials can be reused in process for up to five minutes while the keychain remains unlocked. Lock, sleep, session changes, and credential edits invalidate reuse.

Terminal, SFTP and inspection use separately managed SSH connections. Within a file transfer, SFTP pipelines bounded requests and verifies acknowledgment before publishing an upload at its final path. Server-changing workflows preserve separate authorization, receipt and state readback. An interrupted write can remain unknown.

Public IP providers and authorized remote destinations are contacted directly. See the [data inventory](THIRD-PARTY.md) for destination, scope and retention. The project does not run a cloud backend.
