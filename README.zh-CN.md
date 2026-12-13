<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/wordmark-dark.svg"><img src="Assets/Brand/wordmark.svg" width="310" alt="NodeNook"></picture></p>
<p align="center"><strong>面向 Linux 服务器的原生 macOS 与 Windows 工作台</strong></p>
<p align="center"><a href="README.md">English</a> · <a href="#下载与发行版">下载与发行版</a> · <a href="#从源码构建">从源码构建</a> · <a href="docs/USAGE.md#中文快速索引">使用指南</a></p>
<p align="center"><strong>下载：</strong><a href="https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/v2.0.0">macOS 版（v2.0.0 · Apple 芯片 DMG）</a> · <a href="https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/windows-v2.0.0">Windows 版（windows-v2.0.0 · x64 / ARM64）</a></p>

NodeNook 把 SSH、SFTP、网络诊断和日常 Linux 维护放进同一款原生桌面应用，同时提供 **macOS 版**（SwiftUI / AppKit）与 **Windows 版**（C# / WPF / .NET 10）。适合个人开发者、Linux 初学者和管理少量服务器的用户。添加服务器、核对 SSH 指纹，先看清当前状态，再决定需要做哪些调整。

> [!IMPORTANT]
> **重要声明与使用须知**
>
> 仅在你拥有管理权限或已获明确授权的服务器和网络中使用 NodeNook，并遵守适用法律法规与第三方服务条款。不得用于未经授权的访问、网络攻击、非法经营网络服务或其他违法活动。NodeNook 是免费开源的服务器管理工具，不提供服务器租赁、网络线路、代理服务或商业网络接入。请阅读[完整声明](DISCLAIMER.md)。

NodeNook 是由 [Loyel-Stone](https://github.com/Loyel-Stone) 主导设计、开发和维护的独立开源项目。

本仓库集中维护两个平台的公开源码与发行版本：仓库根目录为 macOS 版（自 `v2.0.0` 起），[`windows/`](windows/) 目录为独立维护的原生 Windows 版（自 `windows-v2.0.0` 起）。早期私有开发历史与工程验证记录另行归档。有关产品演进、技术决策和验证成果，请参阅[开发历程](DEVELOPMENT.md#简体中文)。

![NodeNook 简体中文深色服务器概况（macOS）](docs/images/overview-dark.jpg)

## 可以做什么

- **整理多台服务器。** 将名称、备注、连接信息和已验证的 SSH 身份放在一起，查看当前服务器的内存、磁盘、负载、运行时间与健康状态。
- **初始化和维护 Linux。** 审阅 BBR/fq、Swap、时间设置和 Fail2ban 的建议方案。检查 SSH 与防火墙、读取服务日志，在执行支持的变更前确认操作。
- **通过 SSH 开展工作。** 使用交互式终端、通过 SFTP 浏览和传输文件、运行自己收藏的命令，或在浏览器中打开已有管理页面。
- **管理已安装服务。** 查看 systemd 状态、进程、日志，以及可确认的监听端口和版本。识别常见已安装服务，在既有权限允许时查看 Docker 容器及资源采样、Certbot 证书到期与续期定时器。受支持的服务操作沿用维护确认流程。
- **诊断网络连接。** 查看接口、IPv4/IPv6 路由和监听服务，从所选服务器测试 DNS、TCP、TLS 与 HTTP，按需查询公网 IP 注册、路由与 Spamhaus DROP 信息。
- **备份本地配置。** 导出加密的服务器记录。备份不包含密码或私钥。

两个平台均支持简体中文和英文、浅色和深色石墨灰外观，语言和外观均可跟随系统或在应用中单独设置。

## 查看工作台

### macOS 版

<table>
<tr><td><img src="docs/images/maintenance-light.jpg" alt="macOS 浅色模式下的 Linux 系统与 SSH 维护"><br><strong>维护（macOS）</strong></td><td><img src="docs/images/applications-dark.jpg" alt="macOS 深色模式下的已安装 systemd 服务"><br><strong>应用（macOS）</strong></td></tr>
<tr><td><img src="docs/images/terminal-light.jpg" alt="macOS 交互式 SSH 终端"><br><strong>SSH 终端（macOS）</strong></td><td><img src="docs/images/sftp-light.jpg" alt="macOS SFTP 文件浏览器"><br><strong>SFTP（macOS）</strong></td></tr>
</table>

[查看 macOS 英文浅色概况](docs/images/overview-light.jpg)。

### Windows 版

<table>
<tr><td><img src="docs/images/windows/overview-dark.png" alt="Windows 深色简体中文服务器概况"><br><strong>概况（Windows 11 ARM64）</strong></td><td><img src="docs/images/windows/network-dark.png" alt="Windows 深色模式网络清单"><br><strong>网络（Windows 11 ARM64）</strong></td></tr>
<tr><td><img src="docs/images/windows/terminal-light.png" alt="Windows WebView2 离线 xterm.js 交互式终端"><br><strong>SSH 终端（Windows 11 ARM64）</strong></td><td><img src="docs/images/windows/sftp-light.png" alt="Windows SFTP 文件浏览器"><br><strong>SFTP（Windows 11 ARM64）</strong></td></tr>
</table>

更多 Windows 实机截图：[英文浅色概况](docs/images/windows/overview-light.png) · [维护](docs/images/windows/maintenance-light.png) · [应用](docs/images/windows/applications-dark.png)。

全部 macOS 与 Windows 截图均为当前源码构建的真实原生界面，通过隔离合成演示模式捕获。服务器数据、终端输出和文件列表均为合成示例，未连接真实服务器、钥匙串或 Windows 凭据管理器。

## 下载与发行版

| 平台 | 发行标签 | 分发内容 | 系统要求 |
| --- | --- | --- | --- |
| **macOS（Apple 芯片）** | [`v2.0.0`](https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/v2.0.0) | `NodeNook-2.0.0-arm64.dmg` 与 `.sha256`（ad-hoc 签名，未经 Apple 公证），或使用 Swift 6 从源码构建 | macOS 14+ 部署目标（已在 Apple 芯片验证；Intel 与 macOS 14 运行兼容性未验证） |
| **Windows（x64 / ARM64）** | [`windows-v2.0.0`](https://github.com/Loyel-Stone/NodeNook-OSS/releases/tag/windows-v2.0.0) | Inno Setup 安装包（`-x64.exe` / `-arm64.exe`）、自包含便携版 ZIP、`SHA256SUMS.txt` | Windows 11（x64 或 ARM64）；Microsoft Edge WebView2 Runtime（Windows 11 已预装，仅**工具 → 终端**需要） |

> [!NOTE]
> **签名与验证边界说明**：
> - **macOS（`v2.0.0`）**：`NodeNook-2.0.0-arm64.dmg` 采用 ad-hoc 签名，没有 Developer ID 签名或 Apple 公证。下载后请核对 `NodeNook-2.0.0-arm64.dmg.sha256`，并按[磁盘镜像安装与限制](docs/BUILDING.md#磁盘镜像安装与限制)通过系统**隐私与安全 → 仍要打开**单应用放行，切勿关闭 Gatekeeper 或 SIP。
> - **Windows（`windows-v2.0.0`）**：安装包与便携版**未购买商业代码签名证书**，首次运行可能触发 Windows Defender SmartScreen“未知发布者”提示；运行前请核对 `SHA256SUMS.txt`，或直接在 `windows/` 目录从源码构建。云端自动化验收已覆盖 Windows Server 2025 x64 与 Windows 11 25H2 ARM64（含 ARM64 Prism x64 仿真、原生 Windows 凭据管理器、Windows OpenSSH Agent 命名管道、SFTP 与 Edge WebView2 离线 `xterm.js`）；人工物理机交互体验、物理显示器高 DPI 观感与实体键盘输入法体验暂未在物理 PC 上手操验证。

## 从源码构建

### macOS

需要一台配有 macOS SDK、Swift 6 或更高版本的 Mac。首次构建会获取锁定版本的公开 SwiftPM 依赖。构建无需服务器或云端账户。

```sh
./scripts/build-app.sh
open 'build/NodeNook Public.app'
```

构建生成本地 ad-hoc 签名应用。最低部署目标是 macOS 14，已在 Apple 芯片与 macOS 27.2.1 上取得运行证据，Intel 和 macOS 14 的运行兼容性仍待验证。详见 [macOS 构建要求、测试和签名限制](docs/BUILDING.md#中文快速索引)。

### Windows

需要 Windows 11（x64 或 ARM64）及 [.NET 10 SDK (LTS)](https://dotnet.microsoft.com/download/dotnet/10.0)（编译 `windows/installer/NodeNook.iss` 安装包需另装 Inno Setup 6）。

```powershell
cd windows
dotnet build NodeNook.sln -c Release
dotnet test tests/NodeNook.Tests/NodeNook.Tests.csproj -c Release
dotnet run --project src/NodeNook.App/NodeNook.App.csproj
```

如需在不连接真实服务器或凭据管理器的情况下预览界面，可附加 `-- --demo` 启动合成演示工作区。详见 [`windows/README.zh-CN.md`](windows/README.zh-CN.md) 与 [Windows 构建、打包与分发限制说明](windows/docs/BUILDING.md#中文构建与分发限制说明)。

## 快速开始

1. 选择**添加服务器**，填写 IP、SSH 用户、端口和密码。默认端口是 22，默认用户是 `root`。私钥文件和 SSH Agent 位于**高级选项**。
2. 获取 SSH 指纹，与服务商控制台等独立可信来源核对。确认匹配后保存。有口令的私钥应先通过 SSH Agent（macOS `ssh-agent` 或 Windows OpenSSH Authentication Agent `ssh-agent`）解锁。
3. 查看只读系统概况。打开**工具**使用 SSH 和 SFTP，通过**应用**查看服务，或在**初始化**中审阅建议方案。变更执行前需要确认。结果未知时，先查实际状态再决定是否重试。

远端检查需要 Linux、OpenSSH 访问、已确认的 Ed25519 主机公钥，以及用于服务器端检查的 Python 3。管理写入需要 root 或既有免交互 sudo。软件包操作适用于 Debian / Ubuntu 的 apt 环境。参阅 [macOS 使用指南](docs/USAGE.md#中文快速索引) 与 [Windows 使用指南](windows/docs/USAGE.md#中文快速索引)。

## 数据与限制

服务器记录留在本地设备中：macOS 密码由 **macOS 钥匙串**管理，Windows 密码由 **Windows 凭据管理器**（`advapi32.dll`，本地 JSON 位于 `%LocalAppData%\NodeNookPublic`）管理。SSH 流量发往所选服务器。IP 信息查询按需直连标明来源的数据提供方。更新 DROP 列表后在本机匹配，未命中仅代表这份名单的结果。服务诊断从所选 Linux 服务器发起，针对用户指定的单个目标。NodeNook 没有账户服务或遥测。

NodeNook 可识别受支持的已安装第三方应用，并只读查看受支持的服务、已有 HTTPS 管理面板及所选服务器上已安装客户端提供的状态信息。客户端报告的连接状态无法证明实际流量走向。这些集成已有隔离测试证据，不同部署和版本的兼容性仍待验证。详见[使用指南](docs/USAGE.md#中文快速索引)。

SFTP 删除和替换需要确认。加密备份包含服务器记录，排除密码、私钥、收藏命令、面板书签和终端内容。

[技术架构](docs/ARCHITECTURE.md) · [第三方声明与数据来源](docs/THIRD-PARTY.md) · [可复现的传输测量](docs/PERFORMANCE.md) · [变更记录](CHANGELOG.md)

## 贡献与许可证

普通问题请参考[贡献指南](CONTRIBUTING.md)，涉及安全的报告请参考[安全报告说明](SECURITY.md)。NodeNook 采用 [MIT 许可证](LICENSE)。第三方许可与声明见[第三方清单](docs/THIRD-PARTY.md)与 [`windows/docs/THIRD-PARTY.md`](windows/docs/THIRD-PARTY.md)。
