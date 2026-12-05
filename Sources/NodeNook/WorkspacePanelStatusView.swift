import NodeNookCore
import SwiftUI

struct WorkspacePanelStatusView: View {
    let panels: [WorkspaceBookmark]
    let allowsRemoteRead: Bool
    @ViewState private var panelID: UUID?
    @ViewState private var entering = false
    @ViewState private var token = ""
    @ViewState private var status: WorkspacePanelStatus?
    @ViewState private var issue: String?
    @ViewState private var read: Task<Void, Never>?
    @Environment(\.openURL) private var openURL

    private var panel: WorkspaceBookmark? { panels.first { $0.id == panelID } }

    var body: some View {
        DisclosureGroup(L10n.text("3X-UI 状态"), isExpanded: $entering) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("如该服务是已部署的 3X-UI，可用已有 HTTPS 面板和 Monitor 令牌读取版本与状态。令牌仅用于本次请求。"))
                    .font(.caption).foregroundStyle(.secondary)
                if panels.isEmpty {
                    Text(L10n.text("请先在「工具」保存已有面板地址。")).font(.callout).foregroundStyle(.secondary)
                } else {
                    Picker(L10n.text("管理面板"), selection: $panelID) {
                        Text(L10n.text("选择面板")).tag(UUID?.none)
                        ForEach(panels) { row in Text(row.name).tag(Optional(row.id)) }
                    }.frame(maxWidth: 325)
                    if let panel {
                        SecureField(L10n.text("Monitor 令牌"), text: $token).frame(maxWidth: 325)
                        HStack {
                            Button(L10n.text("读取面板状态")) { fetch(panel) }.disabled(!allowsRemoteRead || read != nil || token.isEmpty)
                            Button(L10n.text("在浏览器打开"), systemImage: "arrow.up.right") {
                                if let url = try? panel.panelURL() { openURL(url) }
                            }.disabled(!allowsRemoteRead)
                        }
                    }
                }
                if read != nil { ProgressView().controlSize(.small) }
                if let status {
                    if let version = status.panelVersion { FactRow(title: L10n.text("面板版本"), value: version) }
                    if let version = status.coreVersion { FactRow(title: L10n.text("核心版本"), value: version) }
                    let classification = status.coreReportedError ? "核心报告故障" : (status.coreState == "running" ? "运行中" :
                        (["stop", "stopped"].contains(status.coreState) ? "未运行" : "未知"))
                    FactRow(title: L10n.text("核心状态"), value: L10n.text(classification))
                    if let sent = status.serverBytesSent, let received = status.serverBytesReceived {
                        FactRow(title: L10n.text("服务器累计发送"), value: ByteCountFormatter.string(fromByteCount: sent, countStyle: .file))
                        FactRow(title: L10n.text("服务器累计接收"), value: ByteCountFormatter.string(fromByteCount: received, countStyle: .file))
                    }
                    Text(L10n.text("此监控接口不提供连接配置、身份数量或每连接流量。")).font(.caption).foregroundStyle(.secondary)
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            }.padding(.top, 6)
        }
        .onChange(of: panelID) { reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        read?.cancel()
        read = nil
        token = ""
        status = nil
        issue = nil
    }

    private func fetch(_ panel: WorkspaceBookmark) {
        let temporary = token
        token = ""
        status = nil
        issue = nil
        read = Task {
            defer { if !Task.isCancelled { read = nil } }
            do {
                let value = try await WorkspacePanelStatus.read(panel: panel, token: temporary)
                if !Task.isCancelled { status = value }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
