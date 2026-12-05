# Build NodeNook from source

Use macOS with Swift 6 or newer and a macOS SDK from the Xcode Command Line Tools or Xcode. Verify the selected toolchain with `xcrun swift --version` and `xcrun --sdk macosx --show-sdk-path`. Tests that exercise embedded Linux programs also require Python 3.

From the source root:

```sh
./scripts/build-app.sh
codesign --verify --deep --strict 'build/NodeNook Public.app'
'build/NodeNook Public.app/Contents/MacOS/NodeNook' --smoke-public-helper
open 'build/NodeNook Public.app'
```

The helper self-check prints `PUBLIC_HELPER_PASS`. SwiftPM resolves dependencies from the public repositories in [Package.resolved](../Package.resolved). The build script packages both executables, English and Simplified Chinese resources, the app icon, and the SwiftTerm notice. It signs the local bundle ad-hoc using the system tool and seals the bundled helper. It requires no Apple Developer membership or personal signing identity.

For general offline tests:

```sh
./scripts/swift.sh test --no-parallel
```

The optional isolated OpenSSH fixture is described in [Performance](PERFORMANCE.md). It does not use a saved server or enable macOS Remote Login.

## Platform and distribution

macOS 14 is the minimum deployment target. The app was built and checked on Apple silicon with macOS 27.2.1. Intel execution and macOS 14 runtime remain unverified. This source build has no Developer ID signature or notarization. Rebuilding can change the ad-hoc code identity and cause macOS to ask again for access to an existing Keychain item. Before granting persistent access, verify the app and item shown by macOS. Keep the OS security settings intact.

## 中文快速索引

使用带 macOS SDK 的 Xcode 命令行工具或 Xcode，确认已选用 Swift 6 或更高版本。执行上面的构建命令会在 `build/` 生成本地签名 App。助手自检应输出 `PUBLIC_HELPER_PASS`。安装运行和最低版本的验证范围见上文；重新构建后，macOS 可能因签名身份改变而重新请求单条目钥匙串授权。

## Local disk image for review

On Apple silicon, run `./scripts/build-dmg.sh` from the source root to create an optimized arm64 App and a compressed disk image in `build/`. Verify the adjacent SHA-256 file from the build directory with `shasum -a 256 -c NodeNook-2.0.0-arm64.dmg.sha256`. The image contains the app and an Applications shortcut. This local image uses an ad-hoc signed App, with no Developer ID signature or Apple notarization. A copied App carrying the macOS download-quarantine attribute was verified on Apple silicon with macOS 27.2.1: Gatekeeper initially blocked it, and the system’s single-app **Open Anyway** approval allowed the native app to run and respond normally. Quarantine remained present and Gatekeeper and SIP stayed enabled. This was a controlled quarantine test, not a browser download from a public release, and does not establish compatibility with every Mac or managed-device policy.

1. Verify the disk image’s SHA-256 against the separately supplied checksum. Open the image and copy `NodeNook.app` to Applications, keeping any existing version until you have a recovery path.
2. Try opening the copied App once. If macOS says Apple cannot verify it, choose **Done** rather than moving it to the Trash.
3. Only if you trust the exact source and checksum, open **System Settings → Privacy & Security**, find the message naming **NodeNook**, and choose **Open Anyway**. Complete macOS authentication and the final **Open** confirmation yourself.
4. Saved SSH passwords may require a separate Keychain approval for this ad-hoc build. Verify the app and the individual item shown by macOS; never enter the password into a chat or a bug report.

Do not disable Gatekeeper or SIP, clear quarantine, or change global app-source policy to make the app run. If the single-app option is unavailable, or macOS reports damage or known malware, stop and use a verified local source build instead. Follow [Apple’s official guidance](https://support.apple.com/en-us/102445). The local review image is not a notarized distribution and no public binary release is currently published.

## 磁盘镜像安装与限制

本地 arm64 镜像采用 ad-hoc 签名，没有 Developer ID 签名或 Apple 公证。已在 Apple 芯片、macOS 27.2.1 上验证带下载隔离属性的 App 副本：首次被 Gatekeeper 阻止，完成系统针对 NodeNook 的单应用「仍要打开」授权后可正常运行与交互；隔离属性、Gatekeeper 和 SIP 均保留。这是受控隔离测试，未通过公开发行页进行真实浏览器下载，也不代表所有 Mac 或受管理设备均可放行。

1. 对照单独提供的摘要核验 DMG 的 SHA-256。打开镜像，将 `NodeNook.app` 复制到「应用程序」。保留已有版本及必要恢复手段。
2. 首次打开复制后的 App。如果系统提示 Apple 无法验证，选择「完成」，不要移到废纸篓。
3. 确认来源和摘要可信后，进入「系统设置 → 隐私与安全」，找到明确命名 NodeNook 的阻止记录，点击「仍要打开」，自行完成系统认证和最后的「打开」确认。
4. 新 ad-hoc 签名可能另外触发已保存 SSH 密码的单条目钥匙串授权。核对系统显示的 App 和条目；不要向聊天或问题报告提供密码。

不要关闭 Gatekeeper、SIP、清除隔离或修改全局应用来源策略。若没有单应用放行入口，或系统报告损坏、已知恶意软件，应停止尝试，改用可信源码在本机构建。参阅 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。当前镜像仅供本地审阅，未作为已公证安装包或公开二进制 Release 发布。
