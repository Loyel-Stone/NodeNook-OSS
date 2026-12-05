import Foundation
import Observation
import Security

@Observable @MainActor public final class NodeStore {
    public private(set) var servers: [NodeConfiguration] = []
    public private(set) var snapshots: [UUID: PublicServerSnapshot] = [:]
    public private(set) var updatedAt: [UUID: Date] = [:]
    public private(set) var status: [UUID: String] = [:]
    public private(set) var busy = false
    public private(set) var activeServerID: UUID?
    public private(set) var storageReady = false
    public private(set) var results: [UUID: [MaintenanceStep]] = [:]
    public private(set) var uncertainWrites: Set<UUID> = []
    public let evidenceLabel: String?
    public private(set) var networkInventories: [UUID: ServerNetworkInventory] = [:]
    public private(set) var serviceDiagnostics: [UUID: ServiceDiagnosticResult] = [:]
    public private(set) var networkStatus: [UUID: String] = [:]
    public let dataDirectory: URL?
    public private(set) var maintenanceNoticeDetail: String?
    public var notice: String? { didSet { maintenanceNoticeDetail = nil } }
    public typealias RemoteExecutor = @Sendable (NodeConfiguration, String, Data?, Bool, TimeInterval) async throws -> Data
    @ObservationIgnored private let execute: RemoteExecutor
    @ObservationIgnored private let storage: any NodeConfigurationStorage
    @ObservationIgnored private let credentials: any CredentialStore
    @ObservationIgnored private var pausedCredentialReads: Set<UUID> = []
    @ObservationIgnored private var networkReadStartedAt: [UUID: ContinuousClock.Instant] = [:]
    public init(storage: any NodeConfigurationStorage, credentials: any CredentialStore, evidenceLabel: String? = nil, dataDirectory: URL? = nil,
                execute: @escaping RemoteExecutor = { server, command, password, writes, timeout in
                    try await PublicSSH.execute(configuration: server, command: command, password: password, writes: writes, timeoutSeconds: timeout)
                }) {
        self.execute = execute
        self.evidenceLabel = evidenceLabel
        self.dataDirectory = dataDirectory
        self.storage = storage; self.credentials = credentials
        do { servers = try storage.load() ?? []; storageReady = true }
        catch { notice = error.localizedDescription }
    }
    public func save(_ server: NodeConfiguration, password: String?) throws {
        guard storageReady, !busy else { throw NodeNookError.storage("请先解决存储错误或等待当前操作完成。") }
        try server.validate()
        var next = servers
        if let index = next.firstIndex(where: { $0.id == server.id }) { next[index] = server } else { next.append(server) }
        let old = servers.first { $0.id == server.id }
        let oldPassword = try credentials.load(for: server.id)
        let sameTarget = try old?.target.identity == server.target.identity
        let passwordMode = server.identityFile == nil && !server.useAgent
        let newPassword = try password.flatMap { $0.isEmpty ? nil : try ServerCredential($0) }
        if passwordMode, newPassword == nil, (!sameTarget || oldPassword == nil) {
            throw NodeNookError.configuration("请为当前服务器目标重新输入 SSH 密码。")
        }
        do {
            if let newPassword { try credentials.save(newPassword, for: server.id) }
            else if !sameTarget || !passwordMode { try credentials.delete(for: server.id) }
            try storage.save(next)
        } catch {
            do {
                if let oldPassword { try credentials.save(oldPassword, for: server.id) }
                else { try credentials.delete(for: server.id) }
            } catch { throw NodeNookError.storage("保存失败，凭据回滚也未完成。请重新核对当前服务器凭据。") }
            throw error
        }
        servers = next
        networkReadStartedAt[server.id] = nil
        if newPassword != nil || !sameTarget || !passwordMode { pausedCredentialReads.remove(server.id) }
        snapshots[server.id] = nil; updatedAt[server.id] = nil; status[server.id] = nil; results[server.id] = nil; networkInventories[server.id] = nil; serviceDiagnostics[server.id] = nil; networkStatus[server.id] = nil; if !sameTarget { uncertainWrites.remove(server.id) }
    }
    public func saveServerMetadata(_ id: UUID, name: String, notes: String) throws {
        guard storageReady, let index = servers.firstIndex(where: { $0.id == id }) else {
            throw NodeNookError.storage(L10n.text("找不到要编辑的服务器。"))
        }
        var next = servers
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        next[index].name = label.isEmpty ? next[index].host : label
        next[index].notes = details.isEmpty ? nil : details
        try next[index].validate()
        if next == servers { return }
        try storage.save(next)
        servers = next
    }

    private func hasCurrentConnection(_ server: NodeConfiguration) -> Bool {
        guard var current = servers.first(where: { $0.id == server.id }) else { return false }
        // Edits to presentation metadata do not invalidate an active connection.
        current.name = server.name
        current.notes = server.notes
        return current == server
    }

    public func remove(_ id: UUID) throws {
        guard storageReady, !busy else { throw NodeNookError.storage("请等待当前操作完成。") }
        let next = servers.filter { $0.id != id }
        // Local-only; no remote command is issued. Restore credential if persistence fails.
        let previous = try credentials.load(for: id)
        try credentials.delete(for: id)
        do { try storage.save(next) }
        catch {
            if let previous { try credentials.save(previous, for: id) }
            throw error
        }
        pausedCredentialReads.remove(id)
        networkReadStartedAt[id] = nil
        servers = next; snapshots[id] = nil; updatedAt[id] = nil; status[id] = nil; results[id] = nil; networkInventories[id] = nil; serviceDiagnostics[id] = nil; networkStatus[id] = nil; uncertainWrites.remove(id)
    }
    public func openWorkspaceTerminal(_ server: NodeConfiguration, command: String? = nil, columns: Int, rows: Int,
                                      receive: @escaping (Data) -> Void, ended: @escaping (Int32?) -> Void) async throws -> WorkspaceTerminalSession {
        let password = try await workspacePassword(server)
        return try WorkspaceTerminalSession(configuration: server, password: password, command: command,
                                     columns: columns, rows: rows, receive: receive, ended: ended)
    }

    public func manageWorkspaceFiles(_ server: NodeConfiguration, action: WorkspaceFileAction, readBackIn: String? = nil) async throws -> WorkspaceRemoteDirectory? {
        let password = try await workspacePassword(server)
        do { return try await WorkspaceSFTP.perform(action, on: server, password: password, readBackIn: readBackIn) }
        catch let failure as WorkspaceFileError { throw failure }
        catch {
            if action.writesRemote { throw MaintenanceError.outcomeUnknown }
            throw error
        }
    }

    public func readWorkspaceApplications(_ server: NodeConfiguration) async throws -> WorkspaceApplicationCatalog {
        guard hasCurrentConnection(server), storageReady else { throw NodeNookError.remoteConnectionsDisabled }
        let password = evidenceLabel == nil ? try await workspacePassword(server) : nil
        let data = try await execute(server, WorkspaceApplicationCatalog.command, password, false, 45)
        let catalog = try WorkspaceApplicationCatalog.decode(data)
        try Task.checkCancellation()
        guard hasCurrentConnection(server) else { throw MaintenanceError.cancelled }
        let startedAt = ContinuousClock.now
        let hasRecentInventory = networkReadStartedAt[server.id].map { $0.duration(to: startedAt) < .seconds(30) } ?? false
        if evidenceLabel == nil, !hasRecentInventory,
           let data = try? await execute(server, PublicNetworkDiagnostics.inventoryCommand, password, false, 45),
           !Task.isCancelled, hasCurrentConnection(server),
           let reply = try? PublicNetworkReply.decode(data), reply.success, let inventory = reply.inventory {
            recordNetworkInventory(inventory, for: server.id, startedAt: startedAt)
        }
        return catalog
    }

    private func recordNetworkInventory(_ inventory: ServerNetworkInventory, for id: UUID, startedAt: ContinuousClock.Instant) {
        if let previous = networkReadStartedAt[id], previous > startedAt { return }
        networkInventories[id] = inventory
        networkReadStartedAt[id] = startedAt
    }

    private func workspacePassword(_ server: NodeConfiguration) async throws -> Data? {
        guard storageReady, hasCurrentConnection(server), evidenceLabel == nil else { throw NodeNookError.remoteConnectionsDisabled }
        let password = try await loadSSHPassword(server)
        if server.identityFile == nil, !server.useAgent, password == nil {
            throw NodeNookError.configuration(L10n.text("此服务器未保存 SSH 密码，请在登录设置中补充。"))
        }
        return password
    }

    private func loadSSHPassword(_ server: NodeConfiguration) async throws -> Data? {
        do {
            let password = server.identityFile == nil && !server.useAgent ? try await credentials.loadForSSH(for: server.id)?.data : nil
            try Task.checkCancellation()
            guard hasCurrentConnection(server) else { throw MaintenanceError.cancelled }
            pausedCredentialReads.remove(server.id)
            return password
        } catch NodeNookError.credentialStore(let status) where status == errSecUserCanceled || status == errSecAuthFailed {
            if hasCurrentConnection(server) { pausedCredentialReads.insert(server.id) }
            throw NodeNookError.credentialStore(status)
        }
    }

    public func workspaceBookmarks(_ server: NodeConfiguration) throws -> [WorkspaceBookmark] {
        let file = try bookmarkFile(server)
        if !FileManager.default.fileExists(atPath: file.path) { return [] }
        let values = try JSONDecoder().decode([WorkspaceBookmark].self, from: LocalWorkspaceBackup.readData(from: file, limit: 1_048_576))
        try validateBookmarks(values)
        return values
    }

    public func saveWorkspaceBookmarks(_ values: [WorkspaceBookmark], for server: NodeConfiguration) throws {
        try validateBookmarks(values)
        let data = try JSONEncoder().encode(values)
        guard data.count <= 1_048_576 else { throw NodeNookError.responseTooLarge }
        try LocalWorkspaceBackup.write(data: data, to: bookmarkFile(server))
    }

    private func validateBookmarks(_ values: [WorkspaceBookmark]) throws {
        guard values.count <= 100, Set(values.map(\.id)).count == values.count else { throw NodeNookError.invalidResponse }
        try values.forEach { try $0.validate() }
    }

    private func bookmarkFile(_ server: NodeConfiguration) throws -> URL {
        guard storageReady, hasCurrentConnection(server), let dataDirectory else { throw NodeNookError.remoteConnectionsDisabled }
        return try dataDirectory.appendingPathComponent("workspace-\(server.id.uuidString)-\(server.target.identity).json")
    }

    public func hasFreshPreflight(_ server: NodeConfiguration, now: Date = Date()) -> Bool {
        guard hasCurrentConnection(server), snapshots[server.id] != nil, let checked = updatedAt[server.id] else { return false }
        return now.timeIntervalSince(checked) >= 0 && now.timeIntervalSince(checked) < 300 && !uncertainWrites.contains(server.id)
    }
    public func refresh(_ server: NodeConfiguration, options: MaintenanceOptions = MaintenanceOptions(), automatic: Bool = false) async {
        // A system refusal pauses implicit reads. An explicit attempt may authorize again.
        guard !automatic || !pausedCredentialReads.contains(server.id) else { return }
        await perform(server, action: nil, options: options)
    }
    public func maintain(_ server: NodeConfiguration, action: MaintenanceAction, authorization: MaintenanceAuthorization,
                         options: MaintenanceOptions = MaintenanceOptions()) async {
        guard hasFreshPreflight(server) else { notice = "请先读取当前状态。预检超过五分钟或上次写入结果未知时，需要重新读取。"; return }
        await perform(server, action: (action, authorization), options: options)
    }
    private func perform(_ server: NodeConfiguration, action: (MaintenanceAction, MaintenanceAuthorization)?, options: MaintenanceOptions) async {
        guard !busy, storageReady, hasCurrentConnection(server) else { return }
        busy = true; activeServerID = server.id; defer { busy = false; activeServerID = nil }
        notice = nil; status[server.id] = action == nil ? "正在读取…" : "正在自动执行并读回，请等待…"
        var requestAttempted = false
        do {
            let command: String
            if let (action, authorization) = action {
                guard options.sshPort == server.sshPort else { throw PublicMaintenanceError.authorization }
                command = try PublicServerMaintenance.writeCommand(action: action, authorization: authorization,
                    targetID: try server.target.identity, hostKey: server.sshHostKey, options: options)
            } else {
                var bound = options; bound.sshPort = server.sshPort
                command = try PublicServerMaintenance.readCommand(options: bound)
            }
            let password = try await loadSSHPassword(server)
            requestAttempted = true
            let data = try await execute(server, command, password, action != nil, action == nil ? 60 : 900)
            let reply = try PublicMaintenanceReply.decode(data)
            if let snapshot = reply.snapshot { snapshots[server.id] = snapshot; updatedAt[server.id] = Date() }
            if action != nil, let steps = reply.steps { results[server.id] = steps }
            if reply.success {
                uncertainWrites.remove(server.id)
                status[server.id] = action == nil ? "SSH 已连接 · 状态已更新" : "操作完成 · 已逐项读回"
            } else {
                if reply.outcome == "unknown" { uncertainWrites.insert(server.id) }
                status[server.id] = reply.outcome == "unknown" ? "结果未知 · 请先重新读取" : "操作未开始或已被拒绝"
                notice = PublicMaintenanceError.message(for: reply.error) + (reply.outcome == "unknown" ? L10n.text("\n请先刷新状态，不要直接重复写入。") : "")
                maintenanceNoticeDetail = reply.error
            }
        } catch {
            status[server.id] = "本次操作未完成"
            if action != nil && requestAttempted { uncertainWrites.insert(server.id) }
            notice = (action == nil || !requestAttempted) ? error.localizedDescription : L10n.text("写入未能确认。请先刷新状态再决定下一步。\n") + error.localizedDescription
        }
    }
    public func inspectNetwork(_ server: NodeConfiguration) async {
        await readNetwork(server, target: nil)
    }
    public func diagnoseService(_ server: NodeConfiguration, target: NetworkDiagnosticTarget) async {
        await readNetwork(server, target: target)
    }
    private func readNetwork(_ server: NodeConfiguration, target: NetworkDiagnosticTarget?) async {
        guard !busy, storageReady, hasCurrentConnection(server) else { return }
        busy = true; activeServerID = server.id
        defer { busy = false; activeServerID = nil }
        notice = nil
        networkStatus[server.id] = "正在通过 SSH 读取服务器网络…"
        do {
            let command = try target.map { try PublicNetworkDiagnostics.diagnosticCommand(target: $0) } ?? PublicNetworkDiagnostics.inventoryCommand
            let password = try await loadSSHPassword(server)
            let startedAt = ContinuousClock.now
            let data = try await execute(server, command, password, false, 90)
            guard hasCurrentConnection(server) else { return }
            let reply = try PublicNetworkReply.decode(data)
            guard reply.success else { throw NodeNookError.configuration(L10n.text("网络报告未能生成，请检查服务器的工具与读取权限。")) }
            if let target {
                guard let result = reply.diagnostic, result.targetURL == target.url else { throw NodeNookError.invalidResponse }
                serviceDiagnostics[server.id] = result
                networkStatus[server.id] = "诊断已完成，请查看各阶段结果。"
            } else {
                guard let inventory = reply.inventory else { throw NodeNookError.invalidResponse }
                recordNetworkInventory(inventory, for: server.id, startedAt: startedAt)
                networkStatus[server.id] = "服务器网络清单已更新。"
            }
            // This read does not replace system preflight or clear an unknown maintenance write.
        } catch {
            networkStatus[server.id] = "本次网络读取未完成；此前结果未更新。"
            notice = error.localizedDescription
        }
    }
    public func importMetadata(_ archive: WorkspaceBackupArchive) throws {
        try archive.validate()
        guard storageReady, !busy else { throw NodeNookError.storage("请等待当前操作完成或解决存储错误。") }
        let existing = Set(servers.map(\.id))
        let next = servers + archive.nodes.filter { !existing.contains($0.id) }
        try storage.save(next); servers = next
        notice = L10n.format("已导入 %@ 台新服务器；已有记录保持原样。凭据需在本机重新配置。", String(next.count - existing.count))
    }
}
