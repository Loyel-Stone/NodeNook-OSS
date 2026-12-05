<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/wordmark-dark.svg"><img src="Assets/Brand/wordmark.svg" width="310" alt="NodeNook"></picture></p>
<p align="center"><strong>面向 Linux 服务器的原生 macOS 工作台</strong></p>
<p align="center"><a href="README.md">English</a> · <a href="#从源码构建">从源码构建</a> · <a href="docs/USAGE.md#中文快速索引">使用指南</a></p>

NodeNook 把 SSH、SFTP、网络诊断和日常 Linux 维护放进同一款 Mac 应用。适合个人开发者、Linux 初学者和管理少量服务器的用户。添加服务器、核对 SSH 指纹，先看清当前状态，再决定需要做哪些调整。

> [!IMPORTANT]
> **重要声明与使用须知**
>
> 仅在你拥有管理权限或已获明确授权的服务器和网络中使用 NodeNook，并遵守适用法律法规与第三方服务条款。不得用于未经授权的访问、网络攻击、非法经营网络服务或其他违法活动。NodeNook 是免费开源的服务器管理工具，不提供服务器租赁、网络线路、代理服务或商业网络接入。请阅读[完整声明](DISCLAIMER.md)。

NodeNook 是由 Loyel-Stone 主导设计、开发和维护的独立项目。[开发历程](DEVELOPMENT.md#简体中文)记录了工作台如何演进，以及这个版本如何验证。

![NodeNook 简体中文深色服务器概况](docs/images/overview-dark.jpg)

## 可以做什么

- **整理多台服务器。** 将名称、备注、连接信息和已验证的 SSH 身份放在一起，查看当前服务器的内存、磁盘、负载、运行时间与健康状态。
- **初始化和维护 Linux。** 审阅 BBR/fq、Swap、时间设置和 Fail2ban 的建议方案。检查 SSH 与防火墙、读取服务日志，在执行支持的变更前确认操作。
- **通过 SSH 开展工作。** 使用交互式终端、通过 SFTP 浏览和传输文件、运行自己收藏的命令，或在浏览器中打开已有管理页面。
- **管理已安装服务。** 查看 systemd 状态、进程、日志，以及可确认的监听端口和版本。识别常见已安装服务，在既有权限允许时查看 Docker 容器及资源采样、Certbot 证书到期与续期定时器。受支持的服务操作沿用维护确认流程。
- **诊断网络连接。** 查看接口、IPv4/IPv6 路由和监听服务，从所选服务器测试 DNS、TCP、TLS 与 HTTP，按需查询公网 IP 注册、路由与 Spamhaus DROP 信息。
- **备份本地配置。** 导出加密的服务器记录。备份不包含密码或私钥。

界面支持简体中文和英文、浅色和深色外观。语言和外观均可跟随系统或在应用中单独设置。

## 查看工作台

<table>
<tr><td><img src="docs/images/network-dark.jpg" alt="深色模式下查看网络接口、路由和监听端口"><br><strong>网络</strong></td><td><img src="docs/images/maintenance-light.jpg" alt="浅色模式下的 Linux 系统与 SSH 维护"><br><strong>维护</strong></td></tr>
<tr><td><img src="docs/images/applications-dark.jpg" alt="深色模式下的已安装 systemd 服务"><br><strong>应用</strong></td><td><img src="docs/images/overview-light.jpg" alt="英文浅色服务器概况"><br><strong>浅色外观</strong></td></tr>
<tr><td><img src="docs/images/terminal-light.jpg" alt="显示合成命令输出的交互式 SSH 终端"><br><strong>SSH 终端</strong></td><td><img src="docs/images/sftp-light.jpg" alt="显示合成目录的 SFTP 文件浏览器"><br><strong>SFTP</strong></td></tr>
</table>

全部截图均为当前源码的原生界面，通过独立 debug 演示配置捕获。服务器数据、终端输出和文件列表均为合成示例，未连接真实服务器或钥匙串凭据。

## 从源码构建

需要一台配有 macOS SDK、Swift 6 或更高版本的 Mac。首次构建会获取锁定版本的公开 SwiftPM 依赖。构建无需服务器或云端账户。

```sh
./scripts/build-app.sh
open 'build/NodeNook Public.app'
```

构建生成本地 ad-hoc 签名应用。最低部署目标是 macOS 14，已在 Apple 芯片与 macOS 27.2.1 上取得运行证据，Intel 和 macOS 14 的运行兼容性仍待验证。详见[构建要求、测试和签名限制](docs/BUILDING.md#中文快速索引)。

本地 arm64 审阅 DMG 采用 ad-hoc 签名，未经 Apple 公证。带下载隔离属性的副本已在实测 Mac 上通过 macOS **隐私与安全 → 仍要打开**运行，系统安全保护保持开启。参阅[安装步骤与限制](docs/BUILDING.md#磁盘镜像安装与限制)。目前未公开发布二进制发行包。

## 快速开始

1. 选择**添加服务器**，填写 IP、SSH 用户、端口和密码。默认端口是 22，默认用户是 `root`。私钥文件和 SSH Agent 位于**高级选项**。
2. 获取 SSH 指纹，与服务商控制台等独立可信来源核对。确认匹配后保存。有口令的私钥应先通过 SSH Agent 解锁。
3. 查看只读系统概况。打开**工具**使用 SSH 和 SFTP，通过**应用**查看服务，或在**初始化**中审阅建议方案。变更执行前需要确认。结果未知时，先查实际状态再决定是否重试。

远端检查需要 Linux、OpenSSH 访问、已确认的 Ed25519 主机公钥，以及用于服务器端检查的 Python 3。管理写入需要 root 或既有免交互 sudo。软件包操作适用于 Debian / Ubuntu 的 apt 环境。参阅[使用指南](docs/USAGE.md#中文快速索引)。

## 数据与限制

服务器记录留在 Mac 上，已保存的密码由 macOS 钥匙串管理。SSH 流量发往所选服务器。IP 信息查询按需直连标明来源的数据提供方。更新 DROP 列表后在本机匹配，未命中仅代表这份名单的结果。服务诊断从所选 Linux 服务器发起，针对用户指定的单个目标。NodeNook 没有账户服务或遥测。

NodeNook 可查看已安装官方 WARP 客户端的版本、服务状态和客户端报告的连接状态，连接状态无法证明流量走向。发现已有 3X-UI 服务时，可通过用户选定的 HTTPS 面板和临时 Monitor 令牌读取接口支持的状态、版本和服务器汇总值。Docker、Certbot、3X-UI 与 WARP 有隔离测试证据。真实部署与版本兼容性仍待验证。SFTP 删除和替换需要确认。加密备份包含服务器记录，排除密码、私钥、收藏命令、面板书签和终端内容。

[技术架构](docs/ARCHITECTURE.md) · [第三方声明与数据来源](docs/THIRD-PARTY.md) · [可复现的传输测量](docs/PERFORMANCE.md) · [变更记录](CHANGELOG.md)

## 贡献与许可证

普通问题请参考[贡献指南](CONTRIBUTING.md)，涉及安全的报告请参考[安全报告说明](SECURITY.md)。NodeNook 采用 [MIT 许可证](LICENSE)。第三方许可与声明见[第三方清单](docs/THIRD-PARTY.md)。
