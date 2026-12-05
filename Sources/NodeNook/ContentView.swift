import AppKit
import NodeNookCore
import SwiftUI

private struct EditorPresentation: Identifiable {
    let id = UUID()
    let server: NodeConfiguration?
}

private struct PendingMaintenance: Identifiable {
    let id = UUID()
    let server: NodeConfiguration
    let action: MaintenanceAction
    let options: MaintenanceOptions
    let summary: [String]
}

struct ContentView: View {
    @Bindable var store: NodeStore
    @Environment(AppPreferences.self) private var preferences
    @ViewState private var selection: UUID?
    @ViewState private var section = "概况"
    @ViewState private var editing: EditorPresentation?
    @ViewState private var editingMetadata: NodeConfiguration?
    @ViewState private var pending: PendingMaintenance?
    @ViewState private var confirmRemoval = false
    @ViewState private var autoRefresh = false
    @ViewState private var backupPassphrase = ""
    @ViewState private var backupConfirmation = ""
    private let sections = ["概况", "网络", "初始化", "维护", "应用", "工具"]
    init(store: NodeStore) {
        self.store = store
        #if DEBUG
        if store.evidenceLabel != nil,
           let page = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_WORKSPACE_PAGE"],
           ["应用", "工具"].contains(page) {
            _section = ViewState(wrappedValue: page)
        }
        #endif
    }
    private var server: NodeConfiguration? { store.servers.first { $0.id == selection } }
    var body: some View {
        let _ = preferences.language
        return NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                if section == "设置" {
                    HStack { Text(L10n.text("设置与备份")).font(.system(size: 19, weight: .semibold)); Spacer() }.padding(22)
                } else if let server {
                    header(server).padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 12)
                    HStack(spacing: 4) {
                        ForEach(sections, id: \.self) { item in
                            NookTab(title: L10n.text(item), selected: section == item) { section = item }
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 18).padding(.bottom, 10)
                }
                Divider()
                if store.evidenceLabel != nil {
                    Text(L10n.text("演示工作区 · 合成数据 · 未连接服务器或钥匙串"))
                        .font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading).background(NookPalette.sidebar.opacity(0.5))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if store.busy, let id = store.activeServerID, id != selection,
                           let active = store.servers.first(where: { $0.id == id }) {
                            Label(L10n.format("正在处理 %@，可切换查看；请等待当前操作完成。", active.name), systemImage: "hourglass")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if let notice = store.notice {
                            Label(L10n.text(notice), systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                            if let detail = store.maintenanceNoticeDetail {
                                DisclosureGroup(L10n.text("技术详情")) {
                                    Text(detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                        }
                        if section == "设置" { settings }
                        else if let server {
                            if section == "概况" { overview(server) }
                            else if section == "网络" { NodeNetworkView(store: store, server: server).id(server.id) }
                            else if section == "应用" {
                                WorkspaceApplicationsView(store: store, server: server) { action, options, summary in
                                    request(server, action: action, options: options, summary: summary)
                                }.id(server.id.uuidString + server.sshEndpoint + server.sshHostKey)
                            } else if section == "工具" {
                                WorkspaceToolsView(store: store, server: server).id(server.id.uuidString + server.sshEndpoint + server.sshHostKey)
                            }
                            else { SystemManagementView(store: store, server: server, setup: section == "初始化") { action, options, summary in
                                request(server, action: action, options: options, summary: summary)
                            }.id(server.id.uuidString + section) }
                        } else {
                            VStack(spacing: 16) {
                                ContentUnavailableView(L10n.text("你的基础设施，从这里开始"), systemImage: "server.rack", description: Text(L10n.text("添加你拥有或获准管理的 Linux 服务器。通过 SSH 查看状态、诊断网络并进行维护。")))
                                Button(L10n.text("添加第一台服务器")) { editing = EditorPresentation(server: nil) }.buttonStyle(.borderedProminent).disabled(!store.storageReady || store.busy)
                            }.frame(maxWidth: .infinity).padding(.vertical, 50)
                        }
                    }.padding(22).frame(maxWidth: 1120, alignment: .leading).frame(maxWidth: .infinity, alignment: .top)
                }.id(section + (selection?.uuidString ?? ""))
            }.background(NookPalette.canvas)
        }
        .sheet(item: $editing) { item in ServerEditor(store: store, existing: item.server) }
        .sheet(item: $editingMetadata) { server in ServerMetadataEditor(store: store, server: server) }
        .sheet(item: $pending) { request in
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.text("确认执行范围")).font(.title2)
                Text("\(request.server.name) · \(request.server.sshEndpoint)")
                Divider()
                ForEach(Array(request.summary.enumerated()), id: \.offset) { _, item in Label(L10n.text(item), systemImage: "checkmark") }
                Text(L10n.text("应用将使用已保存的登录方式执行所列操作。需要管理员权限；执行期间请等待，结果不确定时先读取状态。")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L10n.text("取消")) { pending = nil }
                    Button(L10n.text("授权并自动执行")) {
                        pending = nil
                        do {
                            let grant = MaintenanceAuthorization(targetID: try request.server.target.identity,
                                hostKey: request.server.sshHostKey, action: request.action,
                                expiresAt: Date().addingTimeInterval(120), options: request.options)
                            Task { await store.maintain(request.server, action: request.action, authorization: grant, options: request.options) }
                        } catch { store.notice = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 600)
        }
        .confirmationDialog(L10n.text("移除本地服务器记录？"), isPresented: $confirmRemoval) {
            if let server { Button(L10n.format("移除 %@", server.name), role: .destructive) { do { try store.remove(server.id); selection = nil } catch { store.notice = error.localizedDescription } } }
        } message: { Text(L10n.text("仅移除本机记录和保存的 SSH 密码，不删除远端资源。")) }
        .onChange(of: store.servers.map(\.id)) { previous, ids in
            if let added = ids.first(where: { !previous.contains($0) }) { selection = added; section = "初始化" }
            else if selection == nil || !ids.contains(selection!) { selection = ids.first }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NodeNook.showSettings"))) { _ in section = "设置" }
        .onAppear { if selection == nil { selection = store.servers.first?.id } }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if let server, !store.busy { await store.refresh(server, automatic: true) }
            }
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.format("%d 台服务器", store.servers.count)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Button { editing = EditorPresentation(server: nil) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help(L10n.text("添加服务器")).accessibilityLabel(L10n.text("添加服务器"))
                    .disabled(!store.storageReady || store.busy)
            }.padding(.horizontal, 18).padding(.top, 15).padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(store.servers) { node in
                        let selected = selection == node.id && section != "设置"
                        Button {
                            selection = node.id
                            if section == "设置" { section = "概况" }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "server.rack")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(node.name).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                                    if node.name != node.host {
                                        Text(node.host).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 7)
                            .background(selected ? NookPalette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu {
                            Button(L10n.text("编辑名称和备注…")) { editingMetadata = node }
                            Button(L10n.text("编辑登录设置…")) { editing = EditorPresentation(server: node) }
                                .disabled(store.busy)
                        }
                    }
                }.padding(.horizontal, 18)
            }
            Divider().padding(.horizontal, 16)
            Button { section = "设置" } label: {
                HStack(spacing: 9) { Image(systemName: "gearshape"); Text(L10n.text("设置与备份")); Spacer() }
                    .font(.system(size: 12, weight: .medium)).padding(11)
                    .foregroundStyle(section == "设置" ? .primary : .secondary)
                    .background(section == "设置" ? NookPalette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).padding(10)
        }.background(NookPalette.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 214, max: 260)
            .onChange(of: selection) { _, _ in if section == "设置" { section = "概况" } }
    }
    private func header(_ server: NodeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(server.name).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    Text(server.sshEndpoint).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if store.busy { ProgressView().controlSize(.small) }
                if ["概况", "初始化", "维护"].contains(section) {
                    Button { Task { await store.refresh(server) } } label: { Label(L10n.text("读取系统状态"), systemImage: "arrow.clockwise") }
                        .disabled(store.busy).controlSize(.regular).buttonStyle(.bordered)
                }
                Menu {
                    Button(L10n.text("编辑名称和备注…")) { editingMetadata = server }
                    Button(L10n.text("编辑登录设置…")) { editing = EditorPresentation(server: server) }.disabled(store.busy)
                    Divider()
                    Button(L10n.text("移除本地记录…"), role: .destructive) { confirmRemoval = true }.disabled(store.busy)
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().help(L10n.text("更多服务器操作"))
            }
            HStack(spacing: 7) {
                Text(L10n.text(store.status[server.id] ?? store.networkStatus[server.id] ?? "尚未读取 · 通过 SSH 获取当前状态"))
                if let date = store.updatedAt[server.id] {
                    Text("·")
                    Text(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage))))
                }
                Spacer(minLength: 0)
            }.font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
    private func overview(_ server: NodeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let notes = server.notes, !notes.isEmpty {
                SectionHeading(title: L10n.text("服务器备注"))
                Text(notes).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            if let snapshot = store.snapshots[server.id] {
                VStack(alignment: .leading, spacing: 18) {
                    SectionHeading(title: L10n.text("当前资源"))
                    NookColumns {
                        ResourceMetric(title: L10n.text("内存已用"), used: max(0, snapshot.memoryTotalBytes - snapshot.memoryAvailableBytes), total: snapshot.memoryTotalBytes)
                    } trailing: {
                        ResourceMetric(title: L10n.text("根磁盘已用"), used: max(0, snapshot.diskTotalBytes - snapshot.diskAvailableBytes), total: snapshot.diskTotalBytes)
                    }.padding(14).background(NookPalette.surface)
                    Divider()
                    NookColumns {
                        NookSection {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeading(title: L10n.text("系统概况"))
                                FactRow(title: L10n.text("操作系统"), value: snapshot.os)
                                Divider()
                                FactRow(title: "CPU", value: L10n.format("%@ · %d 核", snapshot.cpu, snapshot.cpuCount))
                                Divider()
                                FactRow(title: L10n.text("运行时间"), value: L10n.format("%d 小时", Int(snapshot.uptimeSeconds / 3600)))
                            }
                        }
                    } trailing: {
                        NookSection {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeading(title: L10n.text("健康检查详情"))
                                Text(snapshot.load).font(.system(size: 21, weight: .medium, design: .monospaced)).monospacedDigit()
                                Text(L10n.text("系统负载（1 / 5 / 15 分钟）")).font(.system(size: 10)).foregroundStyle(.secondary)
                                Divider()
                                FactRow(title: L10n.text("NTP 实际同步"), value: snapshot.ntpSynchronized.map { L10n.text($0 ? "已同步" : "尚未同步") } ?? L10n.text("未知"))
                                if let health = snapshot.health {
                                    DisclosureGroup(L10n.text(health == "No sampled resource or time-sync warnings (not a security audit)" ? "本次采样未发现资源或时间同步警告" : "健康检查有提示，请查看详情")) {
                                        Text(health).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 6)
                                    }.font(.system(size: 11))
                                }
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView(L10n.text("尚未读取 · 通过 SSH 获取当前状态"), systemImage: "waveform.path", description: Text(L10n.text("读取后显示系统、资源用量和运行状态。服务器需支持 SSH、Linux 和 Python 3。")))
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
            }
        }
    }
    private func request(_ server: NodeConfiguration, action: MaintenanceAction, options: MaintenanceOptions, summary: [String]) {
        guard store.hasFreshPreflight(server) else { store.notice = L10n.text("请先读取服务器状态，核对当前环境后再授权。"); return }
        pending = PendingMaintenance(server: server, action: action, options: options, summary: summary)
    }
    private var settings: some View {
        @Bindable var preferences = preferences
        return VStack(alignment: .leading, spacing: 20) {
            NookColumns(minimumColumnWidth: 340) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading(title: L10n.text("偏好设置"))
                    Form {
                        Picker(L10n.text("语言"), selection: $preferences.language) {
                            Text(L10n.text("跟随系统")).tag("system")
                            Text("English").tag("en")
                            Text("简体中文").tag("zh-Hans")
                        }
                        Picker(L10n.text("外观"), selection: $preferences.appearance) {
                            Text(L10n.text("跟随系统")).tag("system")
                            Text(L10n.text("浅色")).tag("light")
                            Text(L10n.text("深色")).tag("dark")
                        }
                    }
                    .formStyle(.columns)
                    .fixedSize(horizontal: true, vertical: false)
                    Toggle(L10n.text("每分钟只读刷新所选服务器"), isOn: $autoRefresh)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } trailing: {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: L10n.text("加密备份"))
                    Text(L10n.text("备份包含服务器配置，不包含密码或私钥。恢复后需重新配置本机凭据。"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        SecureField(L10n.text("备份口令（至少 12 个字符）"), text: $backupPassphrase)
                        SecureField(L10n.text("导出口令确认"), text: $backupConfirmation)
                    }.frame(maxWidth: 300)
                    VStack(alignment: .leading, spacing: 6) { backupButtons }
                }.textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            DisclosureGroup(L10n.text("数据与隐私")) {
                Text(L10n.text("数据目录：~/Library/Application Support/NodeNookPublic\nSSH 密码保存在此版本独立的钥匙串命名空间。备份只包含服务器配置，不包含密码或私钥。"))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 8)
            }.font(.system(size: 12))
        }.controlSize(.small)
    }
    @ViewBuilder private var backupButtons: some View {
        Button(L10n.text("加密导出服务器配置…")) { exportBackup() }.disabled(!store.storageReady || store.busy)
        Button(L10n.text("解密导入公开版配置…")) { importBackup() }.disabled(!store.storageReady || store.busy)
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .binary) }
    private func exportBackup() {
        guard backupPassphrase == backupConfirmation else { store.notice = L10n.text("两次备份口令不一致。"); return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "NodeNookPublic-servers.encrypted.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let data = try LocalWorkspaceEncryption.encrypt(LocalWorkspaceBackup.encodeArchive(nodes: store.servers), passphrase: backupPassphrase); try LocalWorkspaceBackup.write(data: data, to: url); backupPassphrase = ""; backupConfirmation = ""; store.notice = L10n.text("配置已导出。请妥善保管其中的服务器信息。") }
        catch { store.notice = error.localizedDescription }
    }
    private func importBackup() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let data = try LocalWorkspaceBackup.readData(from: url, limit: LocalWorkspaceEncryption.maximumEnvelopeBytes); let plain = try LocalWorkspaceEncryption.decrypt(data, passphrase: backupPassphrase); try store.importMetadata(LocalWorkspaceBackup.decodeArchive(from: plain)); backupPassphrase = ""; backupConfirmation = "" } catch { store.notice = error.localizedDescription }
    }
}

struct ServerEditor: View {
    private struct Endpoint: Equatable {
        let host: String
        let port: UInt16
    }

    private struct ObservedHost {
        let endpoint: Endpoint
        let key: SSHHostKey
    }

    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    var store: NodeStore
    let existing: NodeConfiguration?
    @ViewState private var name: String
    @ViewState private var notes: String
    @ViewState private var host: String
    @ViewState private var port: String
    @ViewState private var user: String
    @ViewState private var identity: String
    @ViewState private var auth: String
    @ViewState private var advanced: Bool
    @ViewState private var password = ""
    @ViewState private var observed: ObservedHost?
    @ViewState private var scan: Task<Void, Never>?
    @ViewState private var error: String?

    init(store: NodeStore, existing: NodeConfiguration?) {
        self.store = store
        self.existing = existing
        _name = ViewState(initialValue: existing?.name ?? "")
        _notes = ViewState(initialValue: existing?.notes ?? "")
        _host = ViewState(initialValue: existing?.host ?? "")
        _port = ViewState(initialValue: String(existing?.sshPort ?? 22))
        _user = ViewState(initialValue: existing?.sshUser ?? "root")
        _identity = ViewState(initialValue: existing?.identityFile ?? "")
        let method = existing.map { $0.useAgent ? "SSH Agent" : ($0.identityFile == nil ? "密码" : "密钥文件") } ?? "密码"
        _auth = ViewState(initialValue: method)
        _advanced = ViewState(initialValue: method != "密码")
    }

    private var address: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var loginUser: String { user.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var endpoint: Endpoint? {
        guard let number = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), number > 0 else { return nil }
        return Endpoint(host: address, port: number)
    }
    private var savedPin: SSHHostKey? {
        guard let existing, let endpoint, existing.host == endpoint.host, existing.sshPort == endpoint.port else { return nil }
        return existing.hostKey
    }
    private var observedPin: SSHHostKey? {
        guard let observed, observed.endpoint == endpoint else { return nil }
        return observed.key
    }

    var body: some View {
        let _ = locale
        return VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text(existing == nil ? "添加服务器" : "编辑服务器")).font(.title2)
            Form {
                Section(L10n.text("服务器登录")) {
                    TextField(L10n.text("服务器 IP"), text: $host)
                    TextField(L10n.text("SSH 端口"), text: $port)
                    TextField(L10n.text("Linux 用户名"), text: $user)
                    if auth == "密码" {
                        SecureField(L10n.text(existing == nil ? "SSH 密码" : "新密码（留空保留）"), text: $password)
                    }
                }
                if existing == nil {
                    Section(L10n.text("服务器资料")) {
                        TextField(L10n.text("名称（可选，默认使用 IP）"), text: $name)
                        TextField(L10n.text("备注（可选）"), text: $notes, axis: .vertical).lineLimit(2...4)
                    }
                }
                DisclosureGroup(L10n.text("高级选项"), isExpanded: $advanced) {
                    Picker(L10n.text("认证方式"), selection: $auth) {
                        ForEach(["密码", "密钥文件", "SSH Agent"], id: \.self) { Text(L10n.text($0)).tag($0) }
                    }
                    if auth == "密钥文件" {
                        TextField(L10n.text("私钥绝对路径"), text: $identity)
                        Text(L10n.text("加密私钥请先载入 SSH Agent。")).font(.caption).foregroundStyle(.secondary)
                    }
                    if savedPin != nil, observedPin == nil {
                        Button(L10n.text("重新获取服务器指纹"), action: discoverHost)
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).frame(height: (advanced ? 302 : 209) + (existing == nil ? 102 : 0))
                .disabled(scan != nil)
            if scan != nil {
                ProgressView(L10n.text("正在获取服务器指纹…")).controlSize(.small)
            }
            if let observedPin {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("核对服务器指纹")).font(.headline)
                    Text(observedPin.fingerprint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Text(L10n.text("请与 VPS 服务商控制台或其他独立可信来源的指纹核对，完全一致才继续。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup(L10n.text("如何查看控制台指纹")) {
                        Text(L10n.text("可在 VPS 服务商控制台运行下面的只读命令。"))
                        Text("ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub").textSelection(.enabled)
                    }.font(.caption)
                }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(L10n.text("取消")) { dismiss() }
                if let observedPin {
                    Button(L10n.text("指纹一致，保存并预检")) { save(pin: observedPin, preflight: true) }
                        .buttonStyle(.borderedProminent).disabled(scan != nil)
                } else if let savedPin {
                    Button(L10n.text("保存")) { save(pin: savedPin, preflight: false) }
                        .buttonStyle(.borderedProminent).disabled(scan != nil)
                } else {
                    Button(L10n.text("获取服务器指纹"), action: discoverHost)
                        .buttonStyle(.borderedProminent).disabled(scan != nil || address.isEmpty)
                }
            }
        }
        .padding(24).frame(width: 560).textFieldStyle(.roundedBorder).background(NookPalette.canvas)
        .onChange(of: endpoint) { _, _ in observed = nil; error = nil }
        .onChange(of: auth) { _, method in if method != "密码" { password = "" } }
        .onDisappear { scan?.cancel() }
    }

    private func validatedEndpoint() throws -> Endpoint {
        try NodeConfiguration.validateAddress(address, user: loginUser)
        guard let endpoint else { throw NodeNookError.configuration(L10n.text("SSH 端口无效。")) }
        if auth == "密码", existing == nil, password.isEmpty { throw MaintenanceError.invalidPassword }
        if auth == "密钥文件", identity.isEmpty {
            throw NodeNookError.configuration(L10n.text("请填写私钥文件路径。"))
        }
        return endpoint
    }

    private func discoverHost() {
        guard scan == nil else { return }
        error = nil
        do {
            let requested = try validatedEndpoint()
            let method = existing?.connectionMethod ?? .direct
            let identityFile = auth == "密钥文件" ? URL(fileURLWithPath: identity) : nil
            let agentSocket = auth == "SSH Agent" ? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] : nil
            scan = Task {
                defer { scan = nil }
                do {
                    let key = try await SSHHostKey.observe(address: requested.host, port: requested.port,
                        connectionMethod: method, identityFile: identityFile, agentSocket: agentSocket)
                    guard !Task.isCancelled, endpoint == requested else { return }
                    observed = ObservedHost(endpoint: requested, key: key)
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func save(pin: SSHHostKey, preflight: Bool) {
        do {
            let endpoint = try validatedEndpoint()
            guard scan == nil, pin == (preflight ? observedPin : savedPin) else { return }
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let usesDefaultName = label.isEmpty || existing.map { $0.name == $0.host } == true
            let node = try NodeConfiguration(id: existing?.id ?? UUID(), name: usesDefaultName ? endpoint.host : label,
                host: endpoint.host, sshPort: endpoint.port, sshUser: loginUser, sshHostKey: pin.publicKey,
                identityFile: auth == "密钥文件" ? identity : nil, useAgent: auth == "SSH Agent",
                connectionMethod: existing?.connectionMethod ?? .direct, notes: notes)
            try store.save(node, password: auth == "密码" ? password : nil)
            dismiss()
            if preflight { Task { await store.refresh(node) } }
        } catch { self.error = error.localizedDescription }
    }
}


private struct ServerMetadataEditor: View {
    let store: NodeStore
    let server: NodeConfiguration
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name: String
    @ViewState private var notes: String
    @ViewState private var issue: String?

    init(store: NodeStore, server: NodeConfiguration) {
        self.store = store
        self.server = server
        _name = ViewState(initialValue: server.name == server.host ? "" : server.name)
        _notes = ViewState(initialValue: server.notes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("编辑名称和备注")).font(.title3.weight(.semibold))
            Text(server.host).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            TextField(L10n.text("名称（可选，默认使用 IP）"), text: $name)
                .accessibilityIdentifier("server.metadata.name")
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("备注（可选）")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $notes).font(.body).frame(height: 67)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(NookPalette.track))
                    .accessibilityLabel(L10n.text("备注（可选）"))
                    .accessibilityIdentifier("server.metadata.notes")
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("保存")) {
                    do {
                        try store.saveServerMetadata(server.id, name: name, notes: notes)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 460)
    }
}
