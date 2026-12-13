# NodeNook development / 开发历程

[English](#english) · [简体中文](#简体中文)

## English

Loyel-Stone leads the design, development, and maintenance of NodeNook, an independent native desktop project (macOS and Windows) for people who manage Linux servers. AI tools assisted with implementation, troubleshooting, testing, and documentation. Loyel-Stone directs the project and reviews release decisions. This summary follows the order recorded in the project's engineering history. This repository contains the curated open-source editions for both platforms: the macOS edition at the repository root (starting from `v2.0.0`, released 2026-12-05) and the Windows edition under `windows/` (starting from `windows-v2.0.0`, released 2026-12-13). Earlier private Git development histories and internal engineering verification records are maintained separately.

| Stage | Platform | Engineering outcome |
| --- | --- | --- |
| Server workspace | macOS | Built a native workspace around saved server records, verified SSH host keys, Keychain credentials, and a Linux system overview. |
| Maintenance and diagnostics | macOS | Added initialization and maintenance workflows with confirmation and follow-up checks, then network diagnostics and on-demand IP registration and routing lookups. |
| Everyday tools | macOS | Refined navigation and added English and Simplified Chinese resources. Brought interactive SSH, SFTP, and saved commands into the workspace. Added recognition of supported installed applications and read-only status checks, including Docker container information and Certbot certificate expiry. |
| Transport and verification (`v2.0.0`) | macOS | Pipelined SFTP requests, tested credential access on macOS, and published the independent source snapshot and arm64 disk image (`NodeNook-2.0.0-arm64.dmg`). |
| Native Windows port (`windows-v2.0.0`) | Windows | Ported the public v2.0.0 feature set, bilingual strings, fixed Linux inspection/maintenance scripts, and neutral light/dark graphite UI natively to C#, WPF, and .NET 10 LTS under `windows/`, using `Tmds.Ssh` (SSH/SFTP/PTY + Windows OpenSSH Agent named pipe), Edge WebView2 with offline `@xterm/xterm`, Windows Credential Manager (`advapi32.dll`), and Inno Setup 6. |
| Cloud Windows acceptance & consolidation | Windows | Verified x64 & ARM64 self-contained installers/portable packages, native Credential Manager, Windows `ssh-agent` named pipe, PTY, staged SFTP & overwrite-interruption recovery, live WebView2 terminal rendering/resize/input, and ARM64 Prism x64 emulation across Windows Server 2025 x64 and Windows 11 25H2 ARM64 CI runners, then consolidated both editions into `NodeNook-OSS` and published `windows-v2.0.0`. |

### Technical stack & verification summary

- **macOS (`v2.0.0`)**: SwiftUI provides the native workspace, AppKit hosts the SwiftTerm terminal, and the macOS OpenSSH client handles SSH using verified host keys. Saved passwords use macOS Keychain. SFTP allows up to 32 outstanding requests per file while staging uploads until write acknowledgements are complete. In a controlled macOS loopback fixture with 20 ms of delay per SFTP response, median 10 MiB upload time fell from 8.13 s to 0.50 s and download time from 8.13 s to 0.56 s ([Reproducible benchmark](docs/PERFORMANCE.md)). For `v2.0.0`, 110 local tests passed and three conditional tests were skipped; native checks ran on Apple silicon with macOS 27.2.1 including quarantined single-app **Open Anyway** verification. Intel and macOS 14 runtime compatibility remain unverified ([macOS build & install evidence](docs/BUILDING.md)).
- **Windows (`windows-v2.0.0`)**: C# / WPF / .NET 10 LTS provides the native desktop interface, `Tmds.Ssh 0.90.1` handles pinned `ssh-ed25519` SSH/SFTP/PTY and native Windows OpenSSH Agent (`\\.\pipe\openssh-ssh-agent`), Edge WebView2 hosts offline `@xterm/xterm` & `@xterm/addon-fit` under strict CSP (`connect-src 'none'`), and Windows Credential Manager (`advapi32.dll`) stores SSH passwords with a 5-minute in-memory session cache invalidated on lock/sleep. Automated verification passed on Windows Server 2025 x64 and Windows 11 25H2 ARM64 (22 unit/integration tests, real Credential Manager, isolated SSH2 password/key/Windows `ssh-agent`/PTY/SFTP/overwrite-interruption E2E, live WebView2 terminal render/resize/input, x64 & ARM64 Inno Setup install/render/uninstall, and ARM64 Prism x64 emulation). Manual physical-PC desktop interaction, physical high-DPI display feel, physical keyboard/IME input, and native x64 physical Windows PC runs remain unverified ([Windows build & limits](windows/docs/BUILDING.md)).

See [Architecture](docs/ARCHITECTURE.md) for the dual-platform layer overview.

## 简体中文

NodeNook 是面向 Linux 服务器管理者的独立原生桌面项目（同时提供 macOS 与 Windows 版本），由 Loyel-Stone 主导设计、开发和维护。开发过程中使用 AI 工具辅助实现、排查问题、测试和整理文档。Loyel-Stone 主导项目方向并审阅发行决策。以下阶段按真实工程记录整理。本仓库集中维护两个平台的公开源码与发行版本：根目录为 macOS 版（自 2026-12-05 `v2.0.0` 起），`windows/` 目录为原生 Windows 版（自 2026-12-13 `windows-v2.0.0` 起）。早期私有 Git 开发历史与内部验证记录另行归档保存。

| 阶段 | 平台 | 工程成果 |
| --- | --- | --- |
| 服务器工作台 | macOS | 建立原生工作台，支持保存服务器记录、核对 SSH 主机密钥、通过钥匙串保存密码以及查看 Linux 系统概况。 |
| 维护与诊断 | macOS | 增加带确认和状态读回的初始化与维护流程，再加入网络诊断和按需查询 IP 注册与路由信息。 |
| 日常工具 | macOS | 改进原生导航，引入英文和简体中文资源，并整合交互式 SSH、SFTP 与命令收藏。支持识别已安装的第三方应用并只读查看状态，例如 Docker 容器信息和 Certbot 证书到期时间。 |
| 传输与验证（`v2.0.0`） | macOS | 实现 SFTP 请求并行，实测 macOS 凭据授权，公开发布独立源码快照与 Apple 芯片磁盘镜像（`NodeNook-2.0.0-arm64.dmg`）。 |
| 原生 Windows 移植（`windows-v2.0.0`） | Windows | 以公开 v2.0.0 为基线，在 `windows/` 下采用 C#、WPF 与 .NET 10 LTS 原生移植完整公开功能、双语词条、固定 Linux 维护/诊断脚本与灰阶浅深色界面，整合 `Tmds.Ssh`（含 Windows OpenSSH Agent 命名管道）、Edge WebView2 离线 `@xterm/xterm`、Windows 凭据管理器（`advapi32.dll`）与 Inno Setup 6。 |
| 云端 Windows 验收与仓库整合 | Windows | 在 Windows Server 2025 x64 与 Windows 11 25H2 ARM64 环境下完成 x64/ARM64 安装包与便携包、原生凭据管理器、Windows `ssh-agent` 命名管道、PTY、staging SFTP 及覆盖中断恢复、真实 WebView2 终端渲染/缩放/输入回环及 ARM64 Prism x64 仿真自动化验收；完成最终视觉精修后整合入 `NodeNook-OSS` 并正式发布 `windows-v2.0.0`。 |

### 技术路线与验证边界

- **macOS（`v2.0.0`）**：工作台使用 SwiftUI，终端由 AppKit 承载 SwiftTerm，SSH 由 macOS 自带 OpenSSH 发起并核对已确认的主机密钥，密码交给 macOS 钥匙串。SFTP 在每个文件传输中最多允许 32 个请求同时在途，上传使用临时文件并在全部写入确认后提交；在 macOS 受控回环（每响应 +20 ms 延迟）测试中，10 MiB 上传中位数由 8.13 秒降至 0.50 秒，下载由 8.13 秒降至 0.56 秒（[可复现的性能测量](docs/PERFORMANCE.md)）。2.0.0 本地测试 110 项通过、3 项条件跳过；已在 Apple 芯片 macOS 27.2.1 完成双语界面、授权主机读取与带隔离属性副本单应用「仍要打开」验证。Intel 与 macOS 14 运行兼容性仍未验证（[macOS 构建与安装说明](docs/BUILDING.md#磁盘镜像安装与限制)）。
- **Windows（`windows-v2.0.0`）**：界面采用 C# / WPF / .NET 10 LTS，传输层使用 `Tmds.Ssh 0.90.1`（固定 `ssh-ed25519`、密码/私钥/Windows `ssh-agent` 命名管道、PTY、staging SFTP），终端由 Edge WebView2 离线托管 `@xterm/xterm` 与 `@xterm/addon-fit`（CSP `connect-src 'none'`），密码由 Windows 凭据管理器保存并带锁屏/休眠自动清空的 5 分钟内存会话缓存。云端 Windows Server 2025 x64 与 Windows 11 25H2 ARM64 自动化验收全部通过；人工物理机交互、物理显示器高 DPI 观感、实体键盘输入法及原生 x64 物理 Windows 电脑交互运行仍未实地验证（[Windows 构建与分发限制](windows/docs/BUILDING.md#中文构建与分发限制说明)）。

双平台架构分层见[技术架构](docs/ARCHITECTURE.md)。
