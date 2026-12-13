# Contributing

NodeNook maintains two independent native desktop clients in this repository: **macOS** (Swift 6 / SwiftUI / AppKit at the repository root) and **Windows** (C# / WPF / .NET 10 LTS under `windows/`).

For ordinary bugs, record the edition (macOS or Windows), app version or revision, OS version and architecture (`arm64` / `x64`), and steps to reproduce. Include the expected and observed behavior. Use sample addresses and synthetic files when sharing evidence. Security or credential concerns belong in a private report as described in [SECURITY.md](SECURITY.md).

Build and run the relevant offline checks for the platform you change:

- **macOS**: follow [docs/BUILDING.md](docs/BUILDING.md) (`./scripts/build-app.sh` and `./scripts/swift.sh test --no-parallel`).
- **Windows**: follow [windows/docs/BUILDING.md](windows/docs/BUILDING.md) (`dotnet build NodeNook.sln -c Release` and `dotnet test tests/NodeNook.Tests/NodeNook.Tests.csproj -c Release` inside `windows/`).

Keep proposals focused and platform changes isolated to the affected edition (do not introduce cross-platform UI abstractions or modify the untouched platform unnecessarily). Add narrowly targeted tests for changes to authentication, write confirmation, transfer integrity, or data isolation. Use a server you own or are authorized to test.

For contributions that change user-facing text, update both English and Simplified Chinese resources (`Sources/NodeNook/Resources/*.lproj/` for macOS; `windows/src/NodeNook.Core/Resources/Localization/*.json` for Windows). Follow the existing SwiftUI (macOS) or WPF (Windows) neutral graphite design patterns, and document any new data recipient or third-party dependency in [docs/THIRD-PARTY.md](docs/THIRD-PARTY.md). By submitting a patch, confirm that you have the right to contribute its code and assets. Where third-party material is involved, identify its source and license.
