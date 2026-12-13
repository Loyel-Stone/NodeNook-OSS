# NodeNook · Windows 版

面向 Linux 服务器的原生 Windows 桌面工作台，与 macOS 版一同在 `NodeNook-OSS` 仓库集中维护。

> **重要声明与使用须知**：仅在你拥有管理权限或已获明确授权的服务器和网络中使用 NodeNook，并遵守适用法律法规与第三方服务条款。NodeNook 是免费开源（MIT）的服务器管理工具，不提供服务器租赁、网络线路、代理服务或商业网络接入。请阅读 [../DISCLAIMER.md](../DISCLAIMER.md)。

完整的双平台介绍、实机截图与发行下载入口请见[仓库主页](../README.zh-CN.md)。

## 技术栈

- **运行时与语言**：.NET 10 (LTS) / C#
- **桌面界面**：WPF (`net10.0-windows`)，白灰浅色与石墨深色视觉，支持简体中文 / English 运行时热切换
- **SSH / SFTP / 终端传输**：`Tmds.Ssh`（MIT），支持认证前 `ssh-ed25519` 主机指纹核验与严格固定、密码 / 私钥文件 / Windows OpenSSH Agent（`\\.\pipe\openssh-ssh-agent`）认证、staging 临时文件安全上传与原子覆盖保护、交互式远端 PTY
- **终端渲染**：`Microsoft.Web.WebView2` 离线加载随应用打包的 `@xterm/xterm` 与 `@xterm/addon-fit`（MIT，严格 CSP `connect-src 'none'`，零外网请求）
- **凭据与本地存储**：Windows 凭据管理器（`advapi32.dll`，命名空间 `org.nodenook.public.ssh-password`），5 分钟内存会话缓存并在锁屏、休眠或修改凭据时清空；本地配置位于 `%LocalAppData%\NodeNookPublic`（支持 `NODENOOK_PUBLIC_TEST_HOME` 测试隔离）

## 构建与运行（在 `windows/` 目录内执行）

```powershell
# 编译整个解决方案（Release）
dotnet build NodeNook.sln -c Release

# 运行单元测试（在 Windows 上执行原生凭据管理器测试）
dotnet test tests/NodeNook.Tests/NodeNook.Tests.csproj -c Release

# 在 Windows 上直接启动
dotnet run --project src/NodeNook.App/NodeNook.App.csproj

# 以隔离合成演示模式启动（Atlas / Cedar，不连接真实服务器或凭据管理器）
dotnet run --project src/NodeNook.App/NodeNook.App.csproj -- --demo

# 发布自包含安装包目录
dotnet publish src/NodeNook.App/NodeNook.App.csproj -c Release -r win-x64 --self-contained true -o dist/win-x64
dotnet publish src/NodeNook.App/NodeNook.App.csproj -c Release -r win-arm64 --self-contained true -o dist/win-arm64
```

## 文档与说明

- [Windows 使用指南](docs/USAGE.md)
- [构建、打包与分发限制说明](docs/BUILDING.md)
- [Windows 第三方声明](docs/THIRD-PARTY.md) 与 [MIT 许可证](LICENSE)
