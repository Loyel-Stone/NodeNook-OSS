# Using NodeNook (Windows Edition)

## Connect to a server

1. Click **+** in the sidebar (or **Add Your First Server**) and enter the server IP, SSH port (default `22`), Linux username (default `root`), and SSH password. Private-key files and Windows OpenSSH Agent are under **Advanced Options**.
2. Click **Fetch Server Fingerprint**. NodeNook negotiates `ssh-ed25519` and aborts before authentication so no credentials are sent. Verify the `SHA256:` fingerprint against your VPS provider console (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`) before saving.
3. For encrypted private keys, start the Windows OpenSSH Authentication Agent service (`ssh-agent`), run `ssh-add C:\path\to\key`, and select **SSH Agent** in NodeNook.
4. Server names and notes can be edited from the sidebar context menu or the `⋯` server menu without disturbing login settings.

## Inspect first, confirm changes

- **Overview** reads system facts, memory/disk usage, load average, uptime, and health observations.
- **Initialize** suggests safe options (BBR/fq persistence, Swap, timezone, NTP, Fail2ban, additive UFW SSH rule) based on the latest preflight snapshot.
- **Maintenance** inspects and performs bounded, confirmed administrative actions. Package operations update apt indexes or download packages without installing upgrades or rebooting. Critical access services (SSH, network, firewall) are protected from stop/restart.
- When a write has an unknown outcome, refresh state before deciding whether to retry.

## Tools, Applications, Network & Backup

- **Tools** provides an interactive SSH terminal (powered by WebView2 + offline `xterm.js`), an SFTP file browser with staging uploads and overwrite/delete confirmation, saved commands (reviewed before execution), and web panel bookmarks (opened in your default browser). Switching servers or leaving Tools disconnects the terminal.
- **Applications** inspects observed `systemd` units, recognizes common services (Docker, Nginx, Apache, Caddy, MySQL/MariaDB, PostgreSQL, Redis, Certbot, Portainer, 1Panel, BaoTa), and supports read-only Docker container/resource sampling, Certbot certificate/timer checks, 3X-UI HTTPS Monitor status (one-time token, no redirects), and WARP read-only inspection.
- **Network** separates SSH server-side inventory & single-target HTTP/HTTPS diagnostics from on-demand public IP lookups (IANA RDAP / ARIN / RIPE / APNIC / AFRINIC; LACNIC fail-closed; RIPEstat; Spamhaus DROP local cache with 24-hour throttle).
- **Settings & Backup** configures language (`System` / `English` / `简体中文`), appearance (`System` / `Light` / `Dark`), optional 1-minute read-only refresh, and PBKDF2-HMAC-SHA256 + AES-256-GCM encrypted server-record export/import (excludes passwords, private keys, bookmarks, and terminal output).

---

## 中文快速索引

1. 添加服务器时默认填写 IP、端口（22）、Linux 用户名（`root`）与密码，密钥文件与 SSH Agent 位于**高级选项**；带口令私钥请先通过 Windows OpenSSH `ssh-agent` 与 `ssh-add` 解锁。
2. 先点击**获取服务器指纹**，与服务商控制台等独立可信来源核对一致后再保存并预检（认证前主动中止，不会提前发送凭据）。
3. **概况**负责只读状态采样；**初始化**与**维护**在写入前展示目标与动作并要求确认；写入结果未知时先刷新状态，不自动重试。
4. **工具**集中提供离线 `xterm.js` 交互式 SSH 终端、带 staging 与覆盖确认的 SFTP 文件浏览器、命令收藏和管理面板书签；离开工具页或切换服务器会立即断开终端。
5. **应用**按实际 `systemd` 证据识别常见服务，并提供 Docker、Certbot、3X-UI（单次 HTTPS Monitor 令牌，禁重定向）与 WARP 的只读观察。
6. **网络**区分服务器侧只读清单/单服务诊断，与按需公网 IP 注册/路由（RDAP / RIPEstat）及 Spamhaus DROP 本地核对（24 小时冷却节流）。
7. **设置与备份**保存在 `%LocalAppData%\NodeNookPublic`，SSH 密码由 Windows 凭据管理器保存并在锁屏、休眠或修改凭据时清空 5 分钟内存缓存；加密备份不包含密码、私钥、收藏或终端内容。
