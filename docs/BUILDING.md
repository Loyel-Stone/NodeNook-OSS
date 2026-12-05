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

On Apple silicon, run `./scripts/build-dmg.sh` from the source root to create an optimized arm64 App and a compressed disk image in `build/`. Verify the adjacent SHA-256 file from the build directory with `shasum -a 256 -c NodeNook-2.0.0-arm64.dmg.sha256`. The image contains the app and an Applications shortcut. This local image uses an ad-hoc signed App. It has no Developer ID signature or Apple notarization and may be rejected by Gatekeeper after downloading. Use a local source build for evaluation. Keep Gatekeeper and system protections enabled.
