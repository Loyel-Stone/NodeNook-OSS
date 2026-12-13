# Changelog

## Windows 2.0.0 (`windows-v2.0.0`)

- Native Windows desktop edition (C# / WPF / .NET 10 LTS) under `windows/`, matching the public macOS v2.0.0 feature set, neutral light/dark graphite design, and live English / Simplified Chinese localization.
- Direct `ssh-ed25519` host key discovery and pinning, password, private-key file, and native Windows OpenSSH Agent (`\\.\pipe\openssh-ssh-agent`) authentication via `Tmds.Ssh`.
- Interactive SSH terminal powered by Microsoft Edge WebView2 hosting offline `@xterm/xterm` and `@xterm/addon-fit` (zero external network requests).
- Staged SFTP file browser with overwrite protection and interruption recovery, saved commands, management panel bookmarks, Linux initialization and daily maintenance, systemd/Docker/Certbot/3X-UI/WARP observation, and network/RDAP/RIPEstat/Spamhaus DROP diagnostics.
- Windows Credential Manager (`advapi32.dll`) password storage with 5-minute in-memory session cache cleared on lock/sleep, PBKDF2-HMAC-SHA256 + AES-256-GCM encrypted server-record backup, and unsigned x64 / ARM64 Inno Setup installers and portable ZIP packages.

## 2.0.0 (macOS · `v2.0.0`)

- Native English and Simplified Chinese workspace for multiple Linux servers, with light and dark appearance.
- Password, private-key file and SSH Agent authentication with a confirmed host key.
- Interactive SSH terminal, SFTP, command favorites and browser links to administration pages.
- Reviewable initialization, routine system maintenance, service inventory and log inspection.
- Network and HTTPS diagnostics, public IP/RDAP/routing lookups and local Spamhaus DROP matching.
- Local Keychain credentials, encrypted server-record backups and pipelined SFTP transfers.
