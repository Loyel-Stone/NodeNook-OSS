import AppKit
import Darwin
import NodeNookCore
import SwiftUI

@main struct NodeNookApp: App {
    @ViewState private var preferences = AppPreferences()
    @ViewState private var directory: ReleaseDataDirectory?
    @ViewState private var keychain = KeychainCredentialStore()
    @ViewState private var store: NodeStore?
    @ViewState private var error: String?
    init() {
        if CommandLine.arguments.contains("--smoke-public-helper") {
            do { try PublicHelperValidation.check(); print("PUBLIC_HELPER_PASS"); exit(0) }
            catch { print("PUBLIC_HELPER_FAIL: \(error)"); exit(1) }
        }
    }
    private var compactFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_COMPACT"] == "1" && ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_FIXTURE"] != nil && ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_TEST_HOME"] != nil
        #else
        false
        #endif
    }
    private var normalFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_NORMAL"] == "1" && ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_FIXTURE"] != nil && ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_TEST_HOME"] != nil
        #else
        false
        #endif
    }
    var body: some Scene {
        WindowGroup("NodeNook") {
            Group {
                if let store { ContentView(store: store) }
                else if let error { ContentUnavailableView(L10n.text("无法打开数据目录"), systemImage: "folder.badge.exclamationmark", description: Text(error)) }
                else { ProgressView(L10n.text("正在打开本地服务器记录…")) }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in
                keychain.clearSSHSession()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                keychain.clearSSHSession()
            }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in
                keychain.clearSSHSession()
            }
            .environment(preferences)
            .environment(\.locale, preferences.locale)
            .preferredColorScheme(preferences.colorScheme)
            .font(.system(size: 13))
            .tint(.blue)
            .frame(minWidth: 900, minHeight: 588)
            .frame(width: compactFixture ? 900 : (normalFixture ? 1100 : nil), height: compactFixture ? 588 : (normalFixture ? 688 : nil))
            .task {
                guard store == nil, error == nil else { return }
                do {
                    let opened: ReleaseDataDirectory
                    if let home = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_TEST_HOME"] {
                        opened = try ReleaseDataDirectory.open(in: URL(fileURLWithPath: home, isDirectory: true))
                    } else { opened = try ReleaseDataDirectory.open() }
                    directory = opened
                    // Cache traversal rejects symlink parents. Use the physical path of
                    // this already-validated public root, never Foundation's alias rewrite.
                    guard let physical = realpath(opened.url.path, nil) else {
                        throw NodeNookError.storage(L10n.text("无法定位公开版数据目录的物理路径。"))
                    }
                    let cacheRoot = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
                    free(physical)
                    #if DEBUG
                    if let fixture = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_FIXTURE"],
                       let home = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_TEST_HOME"],
                       URL(fileURLWithPath: fixture).standardizedFileURL.path.hasPrefix(URL(fileURLWithPath: home).standardizedFileURL.path + "/") {
                        // Explicit isolated GUI fixture: never invokes SSH or Keychain. Visible in every page.
                        let response = try Data(contentsOf: URL(fileURLWithPath: fixture))
                        _ = try PublicMaintenanceReply.decode(response)
                        store = NodeStore(storage: JSONNodeConfigurationStorage(directory: opened.url), credentials: MemoryCredentialStore(),
                            evidenceLabel: "隔离界面测试 · 合成状态 · 未连接服务器／Keychain", dataDirectory: cacheRoot, execute: { _, command, _, writes, _ in
                                // A bounded, opt-in fixture pause makes loading controls observable; never used by real SSH.
                                if ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_UI_SLOW"] == "1" { try await Task.sleep(for: .seconds(8)) }
                                if command.contains("NodeNook workspace application inventory"),
                                   let applications = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_WORKSPACE_FIXTURE"],
                                   URL(fileURLWithPath: applications).standardizedFileURL.path.hasPrefix(URL(fileURLWithPath: home).standardizedFileURL.path + "/") {
                                    return try LocalWorkspaceBackup.readData(from: URL(fileURLWithPath: applications), limit: 131072)
                                }
                                if command.contains("NodeNook network read-only v1"),
                                   let network = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_NETWORK_FIXTURE"],
                                   URL(fileURLWithPath: network).standardizedFileURL.path.hasPrefix(URL(fileURLWithPath: home).standardizedFileURL.path + "/") {
                                    let data = try LocalWorkspaceBackup.readData(from: URL(fileURLWithPath: network), limit: 131072)
                                    _ = try PublicNetworkReply.decode(data)
                                    return data
                                }
                                var object = try JSONSerialization.jsonObject(with: response) as! [String: Any]
                                object["outcome"] = writes ? "confirmed" : "read"
                                if !writes { object["steps"] = [] }
                                return try JSONSerialization.data(withJSONObject: object)
                            })
                    } else {
                        store = NodeStore(storage: JSONNodeConfigurationStorage(directory: opened.url), credentials: keychain, dataDirectory: cacheRoot)
                    }
                    #else
                    store = NodeStore(storage: JSONNodeConfigurationStorage(directory: opened.url), credentials: keychain, dataDirectory: cacheRoot)
                    #endif
                    // Use this bundle's icon in Dock and About, even if macOS cached an earlier build.
                    if let icon = bundledAppIcon() {
                        NSApplication.shared.applicationIconImage = icon
                    }
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                } catch { self.error = error.localizedDescription }
            }
        }.defaultSize(width: compactFixture ? 900 : 1100, height: compactFixture ? 640 : 740)
        .windowResizability(compactFixture || normalFixture ? .contentSize : .automatic)
        .commands { NookCommands(preferences: preferences) }

        Window(L10n.text("关于 NodeNook"), id: "about") {
            NookAboutView()
                .environment(\.locale, preferences.locale)
                .preferredColorScheme(preferences.colorScheme)
        }
        .defaultSize(width: 570, height: 500)
    }
}

private struct NookCommands: Commands {
    @Bindable var preferences: AppPreferences
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = preferences.language
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .appSettings) {
            Button(L10n.text("设置与备份")) {
                NotificationCenter.default.post(name: Notification.Name("NodeNook.showSettings"), object: nil)
            }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .appInfo) {
            Button(L10n.text("关于 NodeNook")) {
                openWindow(id: "about")
            }
        }
    }
}

private struct NookAboutView: View {
    private enum Document: String, CaseIterable {
        case notice, license

        var title: String {
            switch self {
            case .notice: L10n.text("使用声明")
            case .license: L10n.text("MIT 许可证")
            }
        }

        var resource: (name: String, fileExtension: String) {
            switch self {
            case .notice: ("DISCLAIMER", "md")
            case .license: ("LICENSE", "txt")
            }
        }
    }

    @ViewState private var selected = Document.notice

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let icon = bundledAppIcon() {
                    Image(nsImage: icon).resizable().frame(width: 52, height: 52)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("NodeNook").font(.title2.bold())
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(version).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Picker(L10n.text("法律文档"), selection: $selected) {
                ForEach(Document.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Divider()
            ScrollView {
                Text(documentContent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .id(selected)
        }
        .padding(22)
        .frame(minWidth: 400, minHeight: 350)
    }

    private var documentContent: AttributedString {
        let resource = selected.resource
        guard let url = Bundle.main.url(forResource: resource.name, withExtension: resource.fileExtension),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return AttributedString(L10n.text("此构建未包含所选法律文档。"))
        }
        if selected == .notice,
           var formatted = try? AttributedString(markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            let linkedRanges = formatted.runs.filter { $0.link != nil }.map(\.range)
            for range in linkedRanges { formatted[range].link = nil }
            return formatted
        }
        return AttributedString(content)
    }
}

@MainActor
private func bundledAppIcon() -> NSImage? {
    guard let url = Bundle.main.url(forResource: "NodeNook", withExtension: "icns") else { return nil }
    return NSImage(contentsOf: url)
}
