# Using NodeNook

## Connect to a server

Add an IP address, SSH port, and Linux login. Confirm the Ed25519 fingerprint against a trusted source before sending credentials. SSH Agent and private-key files are under Advanced options. For an encrypted key, use `ssh-add /path/to/key` to unlock it in the Agent, then select SSH Agent in NodeNook. The app must be able to reach that Agent’s socket. Server names and notes can be edited from the sidebar without changing the login.

## Inspect first, confirm changes

Use Overview to read actual system state. Initialize shows a plan based on that system’s supported features and existing settings. Maintenance inspects the firewall, SSH protection, services and logs. Package actions update apt indexes or download packages. They do not install a distribution upgrade. Supported administrative actions require root or noninteractive sudo, and preserve access-critical services. When a write has an unknown outcome, refresh the relevant state before deciding whether to repeat it.

## Work in the terminal and file browser

Tools contains the interactive terminal, SFTP, saved commands, and web panel bookmarks. The terminal follows the selected server and disconnects when leaving Tools or switching servers. Review the selected server and command before sending a saved command. In Remote Files, browse to a directory first. Upload, download, create folders, rename files, and confirm deletion or replacement. Web panel links open in the default browser.

## Services and network

Applications shows observed systemd units and available service information. Installed or observed status can differ from running or enabled status. Network separates local-to-server SSH from tests that run on the Linux host. A DNS or TCP success alone does not imply that TLS or HTTP worked. Public IP information can be incomplete. Use the displayed provider and timestamp when interpreting it.

## Export server records

Settings & Backup encrypts exported server metadata. Keep the passphrase separately. Passwords, private keys, saved commands, panel bookmarks and terminal output are not carried by the backup. Deleting a saved server removes its local record, not remote data.

## 中文快速索引

添加服务器时先核对 Ed25519 指纹；带口令私钥使用 `ssh-add` 解锁后，在应用里选 SSH Agent。概况负责只读检查，初始化和维护会在写入前展示目标和操作。工具页集中提供终端、SFTP、命令及管理页面，切换服务器会断开终端。网络页区分 SSH 与远端发起的服务诊断。设置与备份可以加密导出服务器资料，不导出凭据、收藏及终端内容。

## Existing application observations

The Applications list starts with installed or loaded systemd units. Conventional unit names identify Docker Engine, Nginx, Apache (`apache2` and `httpd`), Caddy, MySQL, MariaDB, PostgreSQL, Redis, Certbot, Portainer, 1Panel, and BaoTa when their expected evidence is present. A manually saved unit is a bookmark and may later become unavailable. Service activity and boot configuration are separate. Package versions are displayed when the installed package owning the unit can be resolved on an apt system. Use the existing management bookmarks for panels hosted separately.

- **Docker:** Open the observed Docker Engine service and expand its read-only section. NodeNook uses the selected SSH user's existing permission to query the standard local Docker socket. The inventory lists up to 40 containers, including stopped containers. It samples CPU and memory for running containers and recognizes standard Portainer images. Remote Docker contexts, rootless sockets, compose inventory, container files, environment variables, and container management are outside this view. Docker socket access grants substantial local privileges. NodeNook never adds accounts to the Docker group or requests elevated access.
- **Certbot:** Open its observed service to read public certificate expiration and supported systemd renewal timer state, whether enabled, and the next scheduled run if available. This requires read access to the standard Certbot certificate directories and a working OpenSSL CLI. NodeNook skips private-key paths and does not run renewal. Cron, custom paths, and renewal success are not inferred from a timer.
- **3X-UI:** For an observed service, select an existing HTTPS management bookmark and enter a Monitor token for a one-time status read. Use a token with the intended read-only scope. TLS failures, redirects and missing or inaccessible routes fail closed.
- **WARP:** The client or package must already be present. Status is read over SSH. Reported connectivity, route information, and verified traffic carriage remain separate.

Docker, Certbot, 3X-UI and WARP behavior is covered by isolated or synthetic tests. Real deployment compatibility for these integrations is still unverified.

### 中文应用索引

应用页以实际观察到的 systemd 单元为依据。常见单元名称可识别 Docker、Nginx、Apache、Caddy、MySQL／MariaDB、PostgreSQL、Redis、Certbot、Portainer、1Panel 和宝塔。收藏是用户保存的记录，可能对应后来已卸载的服务。运行状态与开机配置分别显示，只有能核实单元的软件包归属时才显示包版本。

Docker 详情使用当前 SSH 用户已有权限读取标准本地套接字，最多显示 40 个容器，并采样正在运行的容器的 CPU 与内存。它能识别标准 Portainer 镜像。Certbot 详情仅检查标准目录中的公开证书到期时间和支持的续期定时器。定时器状态不能证明续期成功。两者都不会提升权限。3X-UI 使用用户提供的 HTTPS 面板和单次 Monitor 令牌，只读受支持的状态。WARP 只显示现有客户端的状态。各专用集成的真实部署兼容性仍待验证。
