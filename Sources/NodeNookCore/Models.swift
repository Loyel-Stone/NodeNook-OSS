import Foundation
import CryptoKit

public enum NodeNookError: Error, Equatable, LocalizedError, Sendable {
    case configuration(String), storage(String), credentialStore(Int32), ssh(TunnelFailure)
    case invalidResponse, responseTooLarge, redirectBlocked, offline, timeout, transport, remoteConnectionsDisabled
    public var errorDescription: String? {
        switch self {
        case .configuration(let text), .storage(let text): L10n.text(text)
        case .credentialStore(let code): L10n.format("凭据保存失败（%@），请检查钥匙串权限。", String(code))
        case .ssh(let failure): failure.localizedDescription
        case .invalidResponse: L10n.text("返回的数据无效，未覆盖已有状态。")
        case .responseTooLarge: L10n.text("响应超过安全上限。")
        case .redirectBlocked: L10n.text("已阻止请求重定向。")
        case .offline: L10n.text("服务器无法连接，请检查地址与网络。")
        case .timeout: L10n.text("连接超时；写入结果可能未知，请先刷新状态。")
        case .transport: L10n.text("连接中断，请重新读取状态。")
        case .remoteConnectionsDisabled: L10n.text("该连接不符合当前安全要求。")
        }
    }
}
func deviceDigest(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
public enum MaintenanceError: Error, Equatable, LocalizedError, Sendable {
    case invalidPassword, localTransport, expired, identityNotConfirmed, rejected, hostKey, authentication, timeout, cancelled, outcomeUnknown
    public var errorDescription: String? {
        switch self {
        case .invalidPassword: L10n.text("密码不能为空或包含控制字符。")
        case .localTransport: L10n.text("无法建立安全认证通道。")
        case .expired: L10n.text("授权已过期，请重新确认目标及动作。")
        case .identityNotConfirmed: L10n.text("请先通过可信渠道确认服务器公钥。")
        case .hostKey: L10n.text("服务器身份不匹配，连接已停止。")
        case .authentication: L10n.text("SSH 认证失败，请检查账户及认证方式。")
        case .timeout: L10n.text("连接超时，请重新读取状态。")
        case .cancelled: L10n.text("操作已取消。")
        case .rejected: L10n.text("服务器拒绝了操作，请检查权限及前置条件。")
        case .outcomeUnknown: L10n.text("写入结果未知。请先刷新状态，勿直接重复写入。")
        }
    }
}
public struct MaintenanceTarget: Equatable, Sendable {
    public let address: String
    public let port: UInt16
    public let user: String
    public let hostKey: SSHHostKey
    public let identity: String
    public init(address: String, port: UInt16 = 22, user: String, hostKey: SSHHostKey, independentlyConfirmed: Bool) throws {
        guard independentlyConfirmed else { throw MaintenanceError.identityNotConfirmed }
        try NodeConfiguration.validateAddress(address, user: user)
        guard port > 0 else { throw NodeNookError.configuration(L10n.text("SSH 端口无效。")) }
        self.address = address; self.port = port; self.user = user; self.hostKey = hostKey
        identity = deviceDigest([address, String(port), user, hostKey.publicKey].joined(separator: "\n"))
    }
}
public struct NodeConfiguration: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var notes: String?
    public var host: String
    public var sshPort: UInt16
    public var sshUser: String
    public var sshHostKey: String
    public var identityFile: String?
    public var useAgent: Bool
    public var connectionMethod: SSHConnectionMethod
    public var sshEndpoint: String {
        let address = host.contains(":") ? "[" + host + "]" : host
        return sshUser + "@" + address + ":" + String(sshPort)
    }
    public var hostKey: SSHHostKey? { try? SSHHostKey(sshHostKey) }
    public var target: MaintenanceTarget { get throws { try MaintenanceTarget(address: host, port: sshPort, user: sshUser, hostKey: SSHHostKey(sshHostKey), independentlyConfirmed: true) } }
    public init(id: UUID = UUID(), name: String, host: String, sshPort: UInt16 = 22, sshUser: String = "root", sshHostKey: String, identityFile: String? = nil, useAgent: Bool = false, connectionMethod: SSHConnectionMethod = .direct, notes: String? = nil) throws {
        self.id = id; self.name = name; self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines); self.host = host; self.sshPort = sshPort; self.sshUser = sshUser
        self.sshHostKey = try SSHHostKey(sshHostKey).publicKey
        self.identityFile = identityFile; self.useAgent = useAgent; self.connectionMethod = connectionMethod
        try validate()
    }
    public static func validateAddress(_ host: String, user: String) throws {
        guard SSHHostKey.isIPAddress(host), user.range(of: "^[a-z_][a-z0-9_-]{0,31}$", options: .regularExpression) != nil else { throw NodeNookError.configuration(L10n.text("请填写服务器 IP 地址及有效的 Linux 用户名。")) }
    }
    public func validate() throws {
        try Self.validateAddress(host, user: sshUser)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100, sshPort > 0 else { throw NodeNookError.configuration(L10n.text("请填写名称和有效 SSH 端口。")) }
        guard (notes?.count ?? 0) <= 2000, notes?.contains("\0") != true else { throw NodeNookError.configuration(L10n.text("备注不能超过 2000 个字符或包含空字符。")) }
        _ = try SSHHostKey(sshHostKey); _ = try connectionMethod.validated()
        if let identityFile { guard identityFile.hasPrefix("/") else { throw NodeNookError.configuration(L10n.text("身份文件需要绝对路径。")) }; try SSHFilePath.validate(identityFile) }
        guard !(useAgent && identityFile != nil) else { throw NodeNookError.configuration(L10n.text("请选择密钥文件或 SSH Agent 其中一种。")) }
    }
}
