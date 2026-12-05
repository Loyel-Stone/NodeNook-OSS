import NodeNookCore
import SwiftUI

struct SystemManagementView: View {
    @Environment(\.locale) private var locale
    @Bindable var store: NodeStore
    let server: NodeConfiguration
    let setup: Bool
    let confirm: (MaintenanceAction, MaintenanceOptions, [String]) -> Void
    @ViewState private var bbr = false
    @ViewState private var swap = false
    @ViewState private var swapMiB = 1024
    @ViewState private var timezone = ""
    @ViewState private var ntp = false
    @ViewState private var protection = false
    @ViewState private var firewallSSH = false
    @ViewState private var unit = ""
    private var snapshot: PublicServerSnapshot? { store.snapshots[server.id] }
    private var options: MaintenanceOptions {
        MaintenanceOptions(persistentBBR: bbr, swapMiB: swap ? swapMiB : 0, timezone: timezone,
                           enableNTP: ntp, installFail2ban: protection, allowSSHFirewall: firewallSSH,
                           sshPort: server.sshPort, serviceUnit: unit)
    }
    var body: some View {
        let _ = locale
        return VStack(alignment: .leading, spacing: 14) {
            if let state = snapshot {
                if let warning = state.configurationWarnings, !warning.isEmpty {
                    Label(L10n.text("无法读取服务器的服务列表。"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let reason = state.bbrPreflightError {
                    Label(PublicMaintenanceError.message(for: reason), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if setup {
                    NookColumns(minimumColumnWidth: 320) {
                        initialization(state)
                    } trailing: {
                        preflightSummary(state)
                    }
                } else { daily(state) }
                Divider()
                results
                status(state)
            } else {
                Text(L10n.text("先点击“读取系统状态”完成环境预检。")).foregroundStyle(.secondary)
            }
        }.font(.system(size: 13)).controlSize(.small)
        .task(id: store.updatedAt[server.id]) {
            guard let s = snapshot else { return }
            let running = s.congestion == "bbr" && s.defaultQueue == "fq" && (s.bbrQueueReady ?? (s.interfaceQueue == "fq"))
            let persistent = s.bbrPersistence?.contains("unit enabled=enabled") == true
            bbr = !(running && persistent) && s.bbrPreflightError == nil
            swap = s.swapBytes == 0 && s.memoryTotalBytes <= 4_294_967_296 && s.diskAvailableBytes > 3_221_225_472
            timezone = ""
            ntp = s.ntpSynchronized == false
            protection = (s.os.lowercased().contains("ubuntu") || s.os.lowercased().contains("debian")) && !s.fail2ban.contains("SSH jail: Status for the jail: sshd")
            firewallSSH = false
        }
    }
    private func preflightSummary(_ s: PublicServerSnapshot) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: L10n.text("当前环境"))
                Text(s.os).font(.system(size: 13, weight: .medium))
                Divider()
                FactRow(title: L10n.text("BBR / 默认队列 / 当前队列"), value: "\(s.congestion) / \(s.defaultQueue) / \(s.interfaceQueue)")
                FactRow(title: L10n.text("Swap 容量"), value: ByteCountFormatter.string(fromByteCount: s.swapBytes, countStyle: .binary))
                FactRow(title: L10n.text("当前时区"), value: s.timezone)
                FactRow(title: L10n.text("NTP 实际同步"), value: s.ntpSynchronized.map { $0 ? L10n.text("已同步") : L10n.text("尚未同步") } ?? L10n.text("未知"))
                Divider()
                Text(L10n.text("按当前环境建议选项。已有合理配置保持原样；冲突或未知配置会停止对应操作。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.textSelection(.enabled)
        }
    }
    private func status(_ s: PublicServerSnapshot) -> some View {
        DisclosureGroup(L10n.text("环境与预检详情")) {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent(L10n.text("工具与权限"), value: s.environment)
                LabeledContent(L10n.text("BBR / 默认队列 / 当前队列"), value: "\(s.congestion) / \(s.defaultQueue) / \(s.interfaceQueue)")
                LabeledContent(L10n.text("BBR 持久化"), value: s.bbrPersistence ?? L10n.text("未知"))
                LabeledContent(L10n.text("服务器开机时长（秒）"), value: s.uptimeSeconds.formatted(.number.precision(.fractionLength(0))))
                if let raw = s.bbrPreflightError ?? s.bbrQueueDetails {
                    DisclosureGroup(L10n.text("队列检测详情")) {
                        Text(raw).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        if s.bbrPreflightError != nil, let queues = s.bbrQueueDetails {
                            Text(queues).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                LabeledContent(L10n.text("Swap 容量"), value: ByteCountFormatter.string(fromByteCount: s.swapBytes, countStyle: .binary))
                LabeledContent(L10n.text("Swap 持久化"), value: s.swapPersistence ?? L10n.text("未知"))
                LabeledContent(L10n.text("当前时区"), value: s.timezone)
                LabeledContent(L10n.text("NTP 实际同步"), value: s.ntpSynchronized.map { $0 ? L10n.text("已同步") : L10n.text("尚未同步") } ?? L10n.text("未知"))
                if let ntpStatus = s.ntpStatus { LabeledContent(L10n.text("NTP 配置与服务"), value: ntpStatus) }
                DisclosureGroup(L10n.text("SSH 与基础安全检查")) {
                    Text(s.sshSecurity ?? L10n.text("未知")).font(.system(size: 11, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(.top, 8).textSelection(.enabled)
        }.font(.system(size: 11))
    }
    private func initialization(_ s: PublicServerSnapshot) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("初始化范围"))
                Toggle(L10n.text("启用 BBR / fq，并配置重启后生效"), isOn: $bbr).disabled(s.bbrPreflightError != nil)
                Toggle(L10n.text("无 Swap 时创建并持久启用"), isOn: $swap)
                if swap {
                    Picker(L10n.text("Swap 大小"), selection: $swapMiB) {
                        Text("1 GiB").tag(1024); Text("2 GiB").tag(2048); Text("4 GiB").tag(4096)
                    }.fixedSize()
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("系统时区（留空保留）")).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    TextField(L10n.text("系统时区（留空保留）"), text: $timezone, prompt: Text(L10n.text("例如 Asia/Shanghai"))).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                }
                Toggle(L10n.text("启用时间同步（保留已运行的时间服务）"), isOn: $ntp)
                Toggle(L10n.text("安装或检查 Fail2ban SSH 防护"), isOn: $protection)
                Toggle(L10n.text("在已启用的 UFW 中保留当前 SSH 端口"), isOn: $firewallSSH)
                Divider()
                Text(L10n.text("不更改 SSH 登录策略，不启用或重置防火墙，不自动升级系统或重启。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("核对范围并初始化…")) {
                    confirm(.initialize, options, setupSummary)
                }.buttonStyle(.borderedProminent).disabled(store.busy || !store.hasFreshPreflight(server) || !hasSelectedOption)
            }
        }
    }
    private var hasSelectedOption: Bool { bbr || swap || !timezone.isEmpty || ntp || protection || firewallSSH }
    private var observedSSHPort: String {
        snapshot?.sshSessionPort.map { L10n.text("服务器 SSH 端口 ") + String($0) } ?? L10n.text("执行前检测到的服务器 SSH 端口")
    }
    private var setupSummary: [String] {
        var lines: [String] = []
        if bbr { lines.append(L10n.text("BBR / fq：当前应用并保存持久化配置")) }
        if swap { lines.append(L10n.format("无现有 Swap 时创建 %d MiB 并持久启用", swapMiB)) }
        if !timezone.isEmpty { lines.append(L10n.format("系统时区：%@", timezone)) }
        if ntp { lines.append(L10n.text("启用时间同步并检查实际同步状态")) }
        if protection { lines.append(L10n.format("检查／安装 Fail2ban，保护 %@", observedSSHPort)) }
        if firewallSSH { lines.append(L10n.format("已启用 UFW 中放行 %@（TCP）", observedSSHPort)) }
        return lines
    }
    private func daily(_ s: PublicServerSnapshot) -> some View {
        NookColumns {
            VStack(alignment: .leading, spacing: 16) {
                systemConfiguration
                Divider()
                updates(s)
            }
        } trailing: {
            VStack(alignment: .leading, spacing: 16) {
                sshProtection(s)
                Divider()
                services(s)
            }
        }.disabled(store.busy)
    }
    private var systemConfiguration: some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("系统配置"))
                Button(L10n.text("持久启用 BBR / fq…")) { ask(.persistBBR) }.disabled(snapshot?.bbrPreflightError != nil)
                HStack(spacing: 8) {
                    Picker("Swap", selection: $swapMiB) {
                        Text("1 GiB").tag(1024)
                        Text("2 GiB").tag(2048)
                        Text("4 GiB").tag(4096)
                    }.fixedSize()
                    Button(L10n.text("无 Swap 时创建…")) {
                        var value = options
                        value.swapMiB = swapMiB
                        ask(.configureSwap, value)
                    }
                }
                HStack(spacing: 8) {
                    TextField(L10n.text("时区，例如 Asia/Shanghai"), text: $timezone)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                    Button(L10n.text("设置时区…")) { ask(.setTimezone) }.disabled(timezone.isEmpty)
                }
                Button(L10n.text("检查并启用时间同步…")) { ask(.enableTimeSync) }
            }
        }
    }
    private func sshProtection(_ s: PublicServerSnapshot) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("SSH 防护与防火墙"))
                FactRow(title: "Fail2ban", value: fail2banServiceState(s.fail2ban))
                DisclosureGroup(L10n.text("技术详情（服务器原文）")) {
                    Text(s.fail2ban).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).padding(.top, 4)
                }.font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("检查／安装 Fail2ban SSH 防护…")) { ask(.installFail2ban) }
                DisclosureGroup(L10n.text("防火墙与已有规则")) {
                    Text(s.firewall).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                }
                Button(L10n.text("允许当前 SSH 端口（仅已启用 UFW）…")) { ask(.allowSSHFirewall) }
                Text(L10n.text("不更改 SSH 登录策略，不启用或重置防火墙，不自动升级系统或重启。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func fail2banServiceState(_ output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline)
        if lines.contains("LoadState=not-found") { return L10n.text("未找到服务") }
        guard lines.contains("LoadState=loaded") else { return L10n.text("未知") }
        if lines.contains("ActiveState=active") { return L10n.text("服务运行中") }
        if lines.contains("ActiveState=inactive") { return L10n.text("服务未运行") }
        if lines.contains("ActiveState=failed") { return L10n.text("服务运行失败") }
        return L10n.text("未知")
    }
    private func updates(_ s: PublicServerSnapshot) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("系统更新"))
                Text(s.updateStatus ?? L10n.text("更新状态未知")).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Button(L10n.text("刷新软件索引…")) { ask(.refreshPackages) }
                Button(L10n.text("下载可用更新包（不安装）…")) { ask(.upgradePackages) }
                Text(L10n.text("下载后不会自动安装、替换系统服务或重启；安装升级需在维护窗口另行安排。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func services(_ s: PublicServerSnapshot) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("系统服务"))
                HStack(spacing: 6) {
                    TextField(L10n.text("服务名称，例如 nginx.service"), text: $unit)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 245)
                    if let units = s.services, !units.isEmpty {
                        Menu {
                            ForEach(units, id: \.self) { item in Button(item) { unit = item } }
                        } label: {
                            Image(systemName: "list.bullet")
                        }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L10n.text("选择已发现服务")).help(L10n.text("选择已发现服务"))
                    }
                }
                Button(L10n.text("读取状态与最近日志")) {
                    Task { await store.refresh(server, options: options) }
                }.disabled(unit.isEmpty)
                HStack {
                    Button(L10n.text("启动…")) { ask(.serviceStart) }
                    Button(L10n.text("停止…")) { ask(.serviceStop) }
                    Button(L10n.text("重启…")) { ask(.serviceRestart) }
                }.disabled(unit.isEmpty)
                if let status = s.serviceStatus { Text(status).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                if let logs = s.serviceLogs, !logs.isEmpty {
                    DisclosureGroup(L10n.text("最近日志")) { Text(logs).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                }
                Text(L10n.text("SSH、网络、防火墙等关键访问服务不提供停止或重启。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func ask(_ action: MaintenanceAction, _ value: MaintenanceOptions? = nil) {
        let effective = value ?? options
        var summary = [action.title]
        if [.installFail2ban, .allowSSHFirewall].contains(action) { summary.append(observedSSHPort) }
        if [.serviceStart, .serviceStop, .serviceRestart].contains(action) { summary.append(L10n.format("服务：%@", effective.serviceUnit)) }
        if action == .setTimezone { summary.append(L10n.format("时区：%@", effective.timezone)) }
        if action == .configureSwap { summary.append(L10n.format("无现有 Swap 时创建 %d MiB", effective.swapMiB)) }
        confirm(action, effective, summary)
    }
    private func stepDetail(_ value: String) -> String {
        switch value {
        case "existing SSH jail retained; current-port coverage not changed or certified": L10n.text("已保留现有 SSH jail；未更改或确认其对当前端口的覆盖。")
        case "actual state read back": L10n.text("执行后已读取当前状态；实际值见上方环境信息。")
        case "index refreshed": L10n.text("软件索引已刷新。")
        case "packages downloaded; not installed": L10n.text("更新包已下载，尚未安装。")
        case "existing configuration retained; no changes required": L10n.text("已有配置已保留，无需修改。")
        default: value
        }
    }
    private func stepState(_ value: String) -> String {
        switch value {
        case "confirmed": L10n.text("已读回确认")
        case "preserved", "skipped": L10n.text("保留原配置")
        case "unknown": L10n.text("结果未知")
        case "rejected": L10n.text("未执行")
        default: L10n.text("未识别的结果状态") + " · " + value
        }
    }
    @ViewBuilder private var results: some View {
        if let steps = store.results[server.id], !steps.isEmpty {
            NookSection {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: L10n.text("最近执行结果"))
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(MaintenanceAction(rawValue: step.title)?.title ?? step.title).fontWeight(.medium); Spacer(); Text(stepState(step.state)).font(.system(size: 11)) }
                            if step.state == "unknown" || step.state == "rejected" {
                                Text(PublicMaintenanceError.message(for: step.detail)).foregroundStyle(.secondary)
                                DisclosureGroup(L10n.text("技术详情")) {
                                    Text(step.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            } else {
                                Text(stepDetail(step.detail)).font(.system(size: 13)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }
}
