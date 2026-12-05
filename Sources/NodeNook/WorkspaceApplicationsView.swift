import NodeNookCore
import SwiftUI

struct WorkspaceApplicationsView: View {
    let store: NodeStore
    let server: NodeConfiguration
    let request: (MaintenanceAction, MaintenanceOptions, [String]) -> Void
    @ViewState private var catalog: WorkspaceApplicationCatalog?
    @ViewState private var chosen: String?
    @ViewState private var details: PublicServerSnapshot?
    @ViewState private var records: [WorkspaceBookmark] = []
    @ViewState private var editor: WorkspaceBookmarkEditor.Item?
    @ViewState private var reading = false
    @ViewState private var issue: String?
    @Environment(\.openURL) private var openURL

    private var panelBookmarks: [WorkspaceBookmark] { records.filter { $0.kind == .panel } }
    private var serviceBookmarks: [WorkspaceBookmark] { records.filter { $0.kind == .service } }
    private var units: [String] {
        let saved = serviceBookmarks.map(\.value)
        let known = (catalog?.units.map(\.unit) ?? []).filter { !saved.contains($0) && ($0 != "warp-svc.service" || warp == nil) }
        return saved + known
    }
    private var warp: WarpReadOnlyStatus? {
        guard let state = store.networkInventories[server.id]?.warp, state.installation != "unknown" else { return nil }
        return state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionHeading(title: L10n.text("已有应用"))
                Spacer()
                if reading { ProgressView().controlSize(.small) }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        readApplications
                        Button(L10n.text("添加已有应用…"), systemImage: "plus", action: addApplication)
                    }
                    HStack {
                        readApplications.labelStyle(.iconOnly)
                        Button(L10n.text("添加已有应用…"), systemImage: "plus", action: addApplication)
                            .labelStyle(.iconOnly)
                    }
                }
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            if let catalog, !catalog.loadedInventoryAvailable || !catalog.installedInventoryAvailable || catalog.truncated {
                Text(L10n.text("系统只返回了部分服务。你也可以按单元名称添加已有应用。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if units.isEmpty, warp == nil {
                Text(L10n.text(catalog == nil ? "读取当前服务器的 systemd 服务，或按名称添加已部署的应用。" : "目前没有读取到可列出的服务。"))
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 14)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    List(selection: $chosen) {
                        if let warp {
                            row("WARP", state: WorkspaceServiceDetails(status: warp.serviceState).active)
                                .tag("warp-client")
                        }
                        ForEach(units, id: \.self) { unit in
                            row(name(for: unit), state: catalog?.units.first { $0.unit == unit }?.active).tag(unit)
                        }
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 154, idealWidth: 185, maxWidth: 205)
                    .frame(height: 341)
                    .accessibilityLabel(L10n.text("已有应用"))
                    Rectangle().fill(NookPalette.track).frame(width: 1, height: 341)
                    VStack(alignment: .leading, spacing: 10) {
                        if chosen == "warp-client", let warp { warpDetail(warp) }
                        else if let chosen { serviceDetail(chosen) }
                        else { Text(L10n.text("选择应用以查看状态和日志。")).font(.callout).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task {
            loadRecords()
            if chosen == nil { chosen = units.first ?? (warp == nil ? nil : "warp-client") }
            #if DEBUG
            if store.evidenceLabel != nil, ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_WORKSPACE_FIXTURE"] != nil {
                await refreshCatalog()
            }
            #endif
        }
        .task(id: chosen) {
            details = nil
            if let chosen, chosen != "warp-client" { await refreshDetails(chosen, automatic: true) }
        }
        .sheet(item: $editor) { item in
            WorkspaceBookmarkEditor(item: item, server: server) { value in
                var next = try store.workspaceBookmarks(server)
                if let index = next.firstIndex(where: { $0.id == value.id }) { next[index] = value }
                else if !next.contains(where: { $0.kind == .service && $0.value == value.value }) { next.append(value) }
                try store.saveWorkspaceBookmarks(next, for: server)
                records = next
                chosen = value.value
            }
        }
    }

    private var readApplications: some View {
        Button(L10n.text("刷新应用列表"), systemImage: "arrow.clockwise") {
            Task { await refreshCatalog() }
        }.disabled(reading || store.busy).help(L10n.text("刷新应用列表"))
    }

    private func addApplication() {
        editor = .init(kind: .service, availablePanels: panelBookmarks)
    }

    private func row(_ title: String, state: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Text(stateTitle(state)).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }

    private func serviceDetail(_ unit: String) -> some View {
        let facts = WorkspaceServiceDetails(status: details?.serviceStatus)
        let inventory = store.networkInventories[server.id]
        let listeners = facts.listeners(in: inventory)
        let record = serviceBookmarks.first { $0.value == unit }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name(for: unit)).font(.title3.weight(.semibold)).textSelection(.enabled)
                Spacer()
                Button(L10n.text("刷新服务详情"), systemImage: "arrow.clockwise") { Task { await refreshDetails(unit) } }
                    .labelStyle(.iconOnly).help(L10n.text("刷新服务详情"))
                    .disabled(store.busy || reading)
            }
            if let record, !record.notes.isEmpty { Text(record.notes).font(.callout).foregroundStyle(.secondary) }
            if let description = catalog?.units.first(where: { $0.unit == unit })?.description, !description.isEmpty {
                Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                FactRow(title: L10n.text("服务名称"), value: unit)
                FactRow(title: L10n.text("运行状态"), value: facts.load == "not-found" ? L10n.text("未找到服务") : stateTitle(facts.active ?? catalog?.units.first { $0.unit == unit }?.active))
                FactRow(title: L10n.text("开机启动"), value: bootTitle(facts.boot ?? catalog?.units.first(where: { $0.unit == unit })?.installation))
                if let version = facts.version { FactRow(title: L10n.text("软件包版本"), value: version) }
                if let pid = facts.processID { FactRow(title: L10n.text("主进程"), value: "\(pid)") }
                if let memory = facts.memoryBytes { FactRow(title: L10n.text("服务内存"), value: ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory)) }
                if let cpu = facts.cpuNanoseconds {
                    FactRow(title: L10n.text("累计 CPU 时间"), value: Measurement(value: Double(cpu) / 1_000_000_000, unit: UnitDuration.seconds).formatted(.measurement(width: .abbreviated, usage: .asProvided)))
                }
            }
            if let raw = details?.serviceStatus, !raw.isEmpty {
                DisclosureGroup(L10n.text("技术详情")) {
                    Text(raw).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.font(.caption)
            }
            if !listeners.isEmpty {
                FactRow(title: L10n.text("主进程监听"), value: listeners.map { "\($0.transport) \($0.localAddress)" }.joined(separator: "\n"))
            } else if details != nil {
                Text(L10n.text("未确认主进程的监听端口。详情可在「网络」查看。")).font(.caption).foregroundStyle(.secondary)
            }
            if let docker = details?.docker { dockerDetail(docker) }
            if let certbot = details?.certbot { certbotDetail(certbot) }
            if unit != "x-ui.service", let logs = details?.serviceLogs, !logs.isEmpty {
                DisclosureGroup(L10n.text("最近日志")) {
                    Text(logs).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if facts.load == "loaded" {
                HStack {
                    if !["x-ui.service", "warp-svc.service", "fail2ban.service"].contains(unit) {
                        ViewThatFits(in: .horizontal) {
                            HStack { serviceActions(unit) }
                            Menu(L10n.text("服务操作")) { serviceActions(unit) }.fixedSize()
                        }
                    }
                    Spacer()
                    if let record {
                        Menu {
                            Button(L10n.text("编辑")) { editor = .init(kind: .service, existing: record, availablePanels: panelBookmarks) }
                            Button(L10n.text("取消收藏")) { remove(record) }
                        } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                            .accessibilityLabel(L10n.text("更多操作"))
                    } else {
                        Button(L10n.text("收藏…")) { editor = .init(kind: .service, service: unit, availablePanels: panelBookmarks) }
                    }
                }.disabled(store.busy)
            }
            if unit == "x-ui.service", facts.load == "loaded" {
                WorkspacePanelStatusView(panels: panelBookmarks, allowsRemoteRead: store.evidenceLabel == nil)
            } else if let panel = panelBookmarks.first(where: { $0.id == record?.panelID }) {
                Button(L10n.text("打开管理面板"), systemImage: "arrow.up.right") {
                    do { openURL(try panel.panelURL()) } catch { self.issue = error.localizedDescription }
                }
            }
        }
    }

    private func dockerDetail(_ docker: WorkspaceDockerSnapshot) -> some View {
        DisclosureGroup(L10n.text("Docker 容器 · 只读")) {
            VStack(alignment: .leading, spacing: 6) {
                FactRow(title: L10n.text("容器清单"), value: readTitle(docker.access))
                if docker.access == .available && docker.containers.isEmpty {
                    Text(L10n.text("此守护进程未返回容器。")).font(.caption).foregroundStyle(.secondary)
                }
                if let resourceAccess = docker.resourceAccess, resourceAccess != .available {
                    FactRow(title: L10n.text("资源统计"), value: readTitle(resourceAccess))
                }
                ForEach(docker.containers) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        FactRow(title: item.portainer ? "Portainer · \(item.name)" : item.name,
                                value: containerState(item.state))
                        if item.cpu != nil || item.memory != nil {
                            FactRow(title: L10n.text("CPU / 内存"), value: "\(item.cpu ?? "—") · \(item.memory ?? "—")")
                        }
                    }
                }
                if docker.truncated {
                    Text(L10n.text("仅显示返回的前 40 项。")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top, 6)
        }.font(.caption)
    }

    private func certbotDetail(_ certbot: WorkspaceCertbotSnapshot) -> some View {
        DisclosureGroup(L10n.text("Certbot 证书与续期 · 只读")) {
            VStack(alignment: .leading, spacing: 6) {
                FactRow(title: L10n.text("证书元数据"), value: readTitle(certbot.access))
                ForEach(certbot.certificates) { certificate in
                    FactRow(title: certificate.name, value: L10n.format("%@ 到期", certificate.expires))
                }
                ForEach(certbot.timers) { timer in
                    FactRow(title: timer.id, value: stateTitle(timer.active) + " · " + bootTitle(timer.installation))
                    if let next = timer.next, !next.isEmpty, next != "n/a" {
                        FactRow(title: L10n.text("下次计划触发"), value: next)
                    }
                }
                if certbot.timerAccess != .available {
                    FactRow(title: L10n.text("续期定时器"), value: readTitle(certbot.timerAccess))
                } else if certbot.timers.isEmpty {
                    Text(L10n.text("未观察到支持的续期定时器，其他调度方式未知。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if certbot.truncated {
                    Text(L10n.text("仅显示返回的前 40 项。")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top, 6)
        }.font(.caption)
    }

    private func readTitle(_ state: WorkspaceReadState) -> String {
        switch state {
        case .available: L10n.text("可读取")
        case .permissionDenied: L10n.text("权限不足")
        case .unavailable: L10n.text("不可用")
        case .unknown: L10n.text("未知")
        }
    }

    private func containerState(_ state: String) -> String {
        switch state {
        case "running": L10n.text("运行中")
        case "exited", "dead": L10n.text("未运行")
        case "created": L10n.text("已创建")
        case "paused": L10n.text("已暂停")
        case "restarting": L10n.text("正在重启")
        case "removing": L10n.text("正在移除")
        default: L10n.text("未知")
        }
    }

    private func warpDetail(_ warp: WarpReadOnlyStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("官方 WARP 客户端 · 只读")).font(.title3.weight(.semibold))
            Divider()
            if let version = warp.version { FactRow(title: L10n.text("版本"), value: version) }
            FactRow(title: L10n.text("服务状态"), value: stateTitle(WorkspaceServiceDetails(status: warp.serviceState).active))
            FactRow(title: L10n.text("客户端报告"), value: stateTitle(warp.clientState))
            Text(L10n.text("连接状态无法证明实际流量出口。客户端类型未验证。")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func serviceActions(_ unit: String) -> some View {
        Button(L10n.text("启动…")) { ask(.serviceStart, unit: unit) }
        Button(L10n.text("停止…")) { ask(.serviceStop, unit: unit) }
        Button(L10n.text("重启…")) { ask(.serviceRestart, unit: unit) }
    }

    private func bootTitle(_ raw: String?) -> String {
        switch raw {
        case "enabled": L10n.text("已启用")
        case "disabled": L10n.text("已停用")
        case "enabled-runtime": L10n.text("本次启动期间启用")
        case "static", "indirect": L10n.text("由其他单元触发")
        case "masked", "masked-runtime": L10n.text("禁止启动")
        default: L10n.text("未知")
        }
    }

    private func ask(_ action: MaintenanceAction, unit: String) {
        request(action, MaintenanceOptions(sshPort: server.sshPort, serviceUnit: unit), [action.title, unit])
    }

    private func stateTitle(_ raw: String?) -> String {
        switch raw {
        case "active": L10n.text("运行中")
        case "inactive": L10n.text("未运行")
        case "failed": L10n.text("运行失败")
        case "connected": L10n.text("已连接")
        case "disconnected": L10n.text("已断开")
        case "activating": L10n.text("正在启动")
        case "deactivating": L10n.text("正在停止")
        case "connecting": L10n.text("正在连接…")
        case "disconnecting": L10n.text("正在断开")
        default: L10n.text("未知")
        }
    }

    private func name(for unit: String) -> String {
        serviceBookmarks.first { $0.value == unit }?.name
            ?? catalog?.units.first { $0.unit == unit }?.productName
            ?? String(unit.dropLast(".service".count))
    }

    private func refreshCatalog() async {
        reading = true
        issue = nil
        defer { reading = false }
        do {
            catalog = try await store.readWorkspaceApplications(server)
            if chosen == nil || (chosen != "warp-client" && !units.contains(chosen!)) { chosen = units.first ?? (warp == nil ? nil : "warp-client") }
        } catch { self.issue = error.localizedDescription }
    }

    private func refreshDetails(_ unit: String, automatic: Bool = false) async {
        let previous = store.updatedAt[server.id]
        await store.refresh(server, options: MaintenanceOptions(sshPort: server.sshPort, serviceUnit: unit), automatic: automatic)
        guard !Task.isCancelled, chosen == unit, store.updatedAt[server.id] != previous else { return }
        details = store.snapshots[server.id]
    }

    private func loadRecords() {
        do { records = try store.workspaceBookmarks(server) } catch { self.issue = error.localizedDescription }
    }

    private func remove(_ record: WorkspaceBookmark) {
        do {
            let next = try store.workspaceBookmarks(server).filter { $0.id != record.id }
            try store.saveWorkspaceBookmarks(next, for: server)
            records = next
        } catch { self.issue = error.localizedDescription }
    }
}
