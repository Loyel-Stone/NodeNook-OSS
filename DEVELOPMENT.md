# NodeNook development / 开发历程

[English](#english) · [简体中文](#简体中文)

## English

Loyel-Stone leads the design, development, and maintenance of NodeNook, an independent macOS project for people who manage Linux servers. AI tools assisted with implementation, troubleshooting, testing, and documentation. Loyel-Stone directs the project and reviews release decisions. This summary follows the order recorded in the project's engineering history. This repository contains the curated open-source edition, starting from the v2.0.0 source snapshot. The complete earlier Git development history and engineering verification records are maintained separately.

| Stage | Engineering outcome |
| --- | --- |
| Server workspace | Built a native workspace around saved server records, verified SSH host keys, Keychain credentials, and a Linux system overview. |
| Maintenance and diagnostics | Added initialization and maintenance workflows with confirmation and follow-up checks, then network diagnostics and on-demand IP registration and routing lookups. |
| Everyday tools | Refined navigation and added English and Simplified Chinese resources. Brought interactive SSH, SFTP, and saved commands into the workspace. Added recognition of supported installed applications and read-only status checks, including Docker container information and Certbot certificate expiry. |
| Transport and verification | Pipelined SFTP requests, tested credential access on macOS, and prepared the independent source and arm64 disk image. |

SwiftUI provides the native workspace, AppKit hosts the SwiftTerm terminal, and the macOS OpenSSH client handles SSH using verified host keys. The app uses macOS Keychain for saved passwords and keeps server records locally. Administrative changes require confirmation, and NodeNook checks the resulting state when possible. [Architecture](docs/ARCHITECTURE.md)

SFTP allows up to 32 outstanding requests per file while staging uploads until write acknowledgements are complete. In a loopback fixture with 20 ms of delay per SFTP response, median 10 MiB upload time fell from 8.13 s to 0.50 s and download time from 8.13 s to 0.56 s. These are controlled measurements. Throughput over the public internet varies. [Reproducible benchmark](docs/PERFORMANCE.md)

For 2.0.0, 110 local tests passed and three conditional tests were skipped. Native checks on Apple silicon with macOS 27.2.1 covered both languages and the About documents. On an authorized Linux test host, the app read system, network, and service information after the first Keychain approval for the final build. A quarantined copy also opened through macOS single-app approval. Intel and macOS 14 runtime compatibility remain unverified. [Build and installation evidence](docs/BUILDING.md)

## 简体中文

NodeNook 是面向 Linux 服务器管理者的独立 macOS 项目，由 Loyel-Stone 主导设计、开发和维护。开发过程中使用 AI 工具辅助实现、排查问题、测试和整理文档。Loyel-Stone 主导项目方向并审阅发行决策。以下阶段按真实工程记录整理，本仓库为经过整理的独立开源发行仓库，从 v2.0.0 源码快照开始。完整的早期 Git 开发历史及工程验证记录另行保存。

| 阶段 | 工程成果 |
| --- | --- |
| 服务器工作台 | 建立原生工作台，支持保存服务器记录、核对 SSH 主机密钥、通过钥匙串保存密码以及查看 Linux 系统概况。 |
| 维护与诊断 | 增加带确认和状态读回的初始化与维护流程，再加入网络诊断和按需查询 IP 注册与路由信息。 |
| 日常工具 | 改进原生导航，引入英文和简体中文资源，并整合交互式 SSH、SFTP 与命令收藏。支持识别已安装的第三方应用并只读查看状态，例如 Docker 容器信息和 Certbot 证书到期时间。 |
| 传输与验证 | 实现 SFTP 请求并行，实测 macOS 凭据授权，准备独立源码和 arm64 磁盘镜像。 |

工作台使用 SwiftUI，终端由 AppKit 承载 SwiftTerm，SSH 由 macOS 自带的 OpenSSH 客户端发起并核对已确认的主机密钥。保存的密码交给 macOS 钥匙串，服务器记录留在本机。管理操作需要确认，条件允许时会读回实际结果。[技术架构](docs/ARCHITECTURE.md)

SFTP 在每个文件传输中最多允许 32 个请求同时在途，上传使用临时文件，收到全部写入确认后才提交。回环测试为每个 SFTP 响应增加 20 ms 延迟，10 MiB 上传中位数由 8.13 秒降至 0.50 秒，下载由 8.13 秒降至 0.56 秒。这些数字来自受控实验，公网传输表现会随环境变化。[可复现的性能测量](docs/PERFORMANCE.md)

2.0.0 的本地测试有 110 项通过、3 项条件跳过。在 Apple 芯片与 macOS 27.2.1 上检查了双语界面和「关于」文档。最终构建首次获得钥匙串授权后，从获准 Linux 测试主机读回了系统、网络和服务信息。带下载隔离属性的副本也通过了 macOS 单应用授权并成功打开。Intel 和 macOS 14 的运行兼容性仍未验证。[构建和安装验证范围](docs/BUILDING.md#磁盘镜像安装与限制)
