import AppKit
import NodeNookCore
import SwiftTerm
import SwiftUI

@MainActor @Observable
final class WorkspaceTerminal: NSObject, @preconcurrency TerminalViewDelegate {
    private(set) var running = false
    private(set) var connecting = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    private(set) var hadSession = false
    private(set) var showingExample = false
    private(set) var result: String?
    @ObservationIgnored private var session: WorkspaceTerminalSession?
    @ObservationIgnored let view = TerminalView(frame: .zero)
    #if DEBUG
    @ObservationIgnored private var exampleRequested = false
    #endif

    override init() {
        super.init()
        view.terminalDelegate = self
        view.nativeBackgroundColor = NSColor(white: 0.10, alpha: 1)
        view.nativeForegroundColor = NSColor(white: 0.94, alpha: 1)
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.setAccessibilityLabel(L10n.text("交互式 SSH 终端"))
    }

    func connect(_ server: NodeConfiguration, store: NodeStore, command: String? = nil) {
        guard session == nil, opening == nil else { return }
        result = nil
        connecting = true
        if hadSession { view.feed(text: "\r\n") }
        opening = Task {
            defer { connecting = false; opening = nil }
            let terminal = view.getTerminal()
            do {
                session = try await store.openWorkspaceTerminal(server, command: command, columns: terminal.cols, rows: terminal.rows) { [weak self] bytes in
                    self?.view.feed(byteArray: Array(bytes)[...])
                } ended: { [weak self] code in
                    guard let self else { return }
                    self.running = false
                    self.session = nil
                    self.result = code.map { L10n.format("SSH 会话已结束（退出状态 %@）。", String($0)) } ?? L10n.text("SSH 会话已断开。")
                }
                running = true
                hadSession = true
                focus()
            } catch is CancellationError {
                return
            } catch { result = error.localizedDescription }
        }
    }

    #if DEBUG
    func showExample() {
        exampleRequested = true
        renderExampleIfSized()
    }

    private func renderExampleIfSized() {
        guard exampleRequested, !showingExample, view.getTerminal().cols >= 60 else { return }
        showingExample = true
        view.feed(text:
            "\u{001B}[1;32mroot@atlas\u{001B}[0m:~# uptime\r\n" +
            " 14:26:08 up 4 days, 2 users, load average: 0.08, 0.04, 0.01\r\n\r\n" +
            "\u{001B}[1;32mroot@atlas\u{001B}[0m:~# ls -lh /srv/example\r\n" +
            "drwxr-xr-x  3 admin  admin  4.0K  releases\r\n" +
            "drwxr-x---  2 admin  admin  4.0K  shared\r\n" +
            "-rw-r--r--  1 admin  admin  1.8K  README.txt\r\n" +
            "-rw-r-----  1 admin  admin  9.4K  healthcheck.log\r\n\r\n" +
            "\u{001B}[1;32mroot@atlas\u{001B}[0m:~# ")
    }
    #endif

    func focus() {
        let view = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }

    func disconnect() { opening?.cancel(); session?.disconnect() }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        session?.resize(columns: newCols, rows: newRows)
        #if DEBUG
        renderExampleIfSized()
        #endif
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { session?.send(Data(data)) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private struct WorkspaceTerminalSurface: NSViewRepresentable {
    let terminal: WorkspaceTerminal
    func makeNSView(context: Context) -> TerminalView { terminal.view }
    func updateNSView(_ nsView: TerminalView, context: Context) {}
}

struct WorkspaceToolsView: View {
    let store: NodeStore
    let server: NodeConfiguration
    @ViewState private var terminal = WorkspaceTerminal()
    @ViewState private var active = "终端"
    @ViewState private var records: [WorkspaceBookmark] = []
    @ViewState private var editor: WorkspaceBookmarkEditor.Item?
    @ViewState private var selectedCommand: WorkspaceBookmark?
    @ViewState private var error: String?
    @Environment(\.openURL) private var openURL

    private let tabs = ["终端", "远程文件", "命令收藏", "管理面板"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 5) {
                ForEach(tabs, id: \.self) { tab in
                    NookTab(title: L10n.text(tab), selected: active == tab) { active = tab }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            switch active {
            case "终端": terminalPane
            case "远程文件": WorkspaceFilesView(store: store, server: server)
            case "命令收藏": recordsPane(.command)
            default: recordsPane(.panel)
            }
        }
        .task { load() }
        .onDisappear { terminal.disconnect() }
        .sheet(item: $editor) { item in
            WorkspaceBookmarkEditor(item: item, server: server) { value in
                var next = try store.workspaceBookmarks(server)
                if let index = next.firstIndex(where: { $0.id == value.id }) { next[index] = value }
                else { next.append(value) }
                try store.saveWorkspaceBookmarks(next, for: server)
                records = next
            }
        }
        .sheet(item: $selectedCommand) { command in
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("运行收藏命令？")).font(.title3.weight(.semibold))
                Text("\(server.name) · \(server.sshEndpoint)").foregroundStyle(.secondary)
                ScrollView { Text(command.value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
                HStack {
                    Spacer()
                    Button(L10n.text("取消")) { selectedCommand = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.text("在终端运行")) {
                        selectedCommand = nil
                        active = "终端"
                        terminal.connect(server, store: store, command: command.value)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(22).frame(width: 500)
        }
    }

    private var terminalPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(server.sshEndpoint).font(.system(.callout, design: .monospaced).weight(.medium))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if terminal.showingExample {
                    Text(L10n.text("合成终端预览")).font(.caption).foregroundStyle(.secondary)
                } else if terminal.connecting {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("正在连接…")).font(.caption).foregroundStyle(.secondary)
                    Button(L10n.text("取消")) { terminal.disconnect() }
                } else if terminal.running {
                    Button(L10n.text("断开")) { terminal.disconnect() }
                } else {
                    Button(L10n.text(terminal.hadSession ? "重新连接" : "连接 SSH")) {
                        terminal.connect(server, store: store)
                    }.buttonStyle(.borderedProminent).disabled(store.evidenceLabel != nil)
                }
            }
            ZStack {
                WorkspaceTerminalSurface(terminal: terminal).accessibilityIdentifier("workspace.terminal")
                if !terminal.hadSession && !terminal.showingExample {
                    Text(L10n.text("使用此服务器保存的 SSH 身份连接。"))
                        .font(.callout).foregroundStyle(Color(white: 0.75)).padding(18).allowsHitTesting(false)
                }
            }
            .containerRelativeFrame(.vertical, alignment: .top) { height, _ in max(225, height - 116) }
            .background(Color(white: 0.10))
            .clipShape(.rect(cornerRadius: 7))
            if let result = terminal.result { Text(result).font(.callout).foregroundStyle(.secondary) }
            if terminal.running {
                Text(L10n.text("离开工具页或切换服务器会断开会话。")).font(.caption).foregroundStyle(.secondary)
            }
        }.onAppear {
            #if DEBUG
            if store.evidenceLabel != nil { terminal.showExample() }
            #endif
            if terminal.running { terminal.focus() }
        }
    }

    private func recordsPane(_ kind: WorkspaceBookmark.Kind) -> some View {
        let values = records.filter { $0.kind == kind }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeading(title: L10n.text(kind == .command ? "命令收藏" : "管理面板"))
                Spacer()
                Button(L10n.text(kind == .command ? "添加命令…" : "添加面板…"), systemImage: "plus") {
                    editor = .init(kind: kind)
                }
            }
            if values.isEmpty {
                Text(L10n.text(kind == .command ? "收藏你自己提供的命令。每次运行前都会显示命令和目标服务器。" : "保存已有应用的管理地址。地址会在默认浏览器打开。"))
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 10)
            }
            ForEach(values) { record in
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.name).fontWeight(.medium)
                        Text(kind == .command ? (record.notes.isEmpty ? record.value : record.notes) : record.value)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if kind == .panel, !record.notes.isEmpty {
                            Text(record.notes).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if kind == .command {
                        Button(L10n.text("运行…")) { selectedCommand = record }.disabled(terminal.running || terminal.connecting)
                    } else {
                        Button(L10n.text("在浏览器打开"), systemImage: "arrow.up.right") {
                            do { openURL(try record.panelURL()) } catch { self.error = error.localizedDescription }
                        }
                    }
                    Menu {
                        Button(L10n.text("编辑")) { editor = .init(kind: kind, existing: record) }
                        Button(L10n.text("删除"), role: .destructive) { remove(record) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(L10n.text("更多操作"))
                }.padding(.vertical, 3)
            }
            if kind == .command, terminal.running {
                Text(L10n.text("断开当前终端后即可运行收藏命令。")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() {
        do { records = try store.workspaceBookmarks(server); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func remove(_ record: WorkspaceBookmark) {
        do {
            let next = try store.workspaceBookmarks(server).filter { $0.id != record.id }
            try store.saveWorkspaceBookmarks(next, for: server)
            records = next
        } catch { self.error = error.localizedDescription }
    }
}

struct WorkspaceBookmarkEditor: View {
    struct Item: Identifiable {
        let id = UUID()
        let kind: WorkspaceBookmark.Kind
        var existing: WorkspaceBookmark?
        var service = ""
        var availablePanels: [WorkspaceBookmark] = []
    }

    let item: Item
    let server: NodeConfiguration
    let save: (WorkspaceBookmark) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var value = ""
    @ViewState private var notes = ""
    @ViewState private var panelID: UUID?
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text(title)).font(.title3.weight(.semibold))
            Text(server.name).font(.callout).foregroundStyle(.secondary)
            TextField(L10n.text("名称"), text: $name)
            if item.kind == .command {
                TextField(L10n.text("命令"), text: $value, axis: .vertical).font(.system(.body, design: .monospaced)).lineLimit(3...7)
                Text(L10n.text("命令保存在本机，请不要把密码或令牌写入收藏。")).font(.caption).foregroundStyle(.secondary)
            } else {
                TextField(L10n.text(item.kind == .panel ? "HTTP 或 HTTPS 地址" : "systemd 服务名称"), text: $value)
            }
            if item.kind == .service, !item.availablePanels.isEmpty {
                Picker(L10n.text("管理面板"), selection: $panelID) {
                    Text(L10n.text("无")).tag(UUID?.none)
                    ForEach(item.availablePanels) { panel in Text(panel.name).tag(Optional(panel.id)) }
                }
            }
            TextField(L10n.text("备注"), text: $notes)
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(L10n.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("保存")) {
                    do {
                        var record = WorkspaceBookmark(kind: item.kind, name: name, value: value, notes: notes)
                        if let existing = item.existing { record.id = existing.id }
                        if item.kind == .service { record.panelID = panelID }
                        try record.validate()
                        try save(record)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value.isEmpty)
            }
        }.padding(22).frame(width: 450)
            .onAppear {
                name = item.existing?.name ?? item.service
                value = item.existing?.value ?? item.service
                notes = item.existing?.notes ?? ""
                panelID = item.existing?.panelID
            }
    }

    private var title: String {
        switch item.kind {
        case .command: item.existing == nil ? "添加命令" : "编辑命令"
        case .panel: item.existing == nil ? "添加面板" : "编辑面板"
        case .service: item.existing == nil ? "添加已有应用" : "编辑已有应用"
        }
    }
}
