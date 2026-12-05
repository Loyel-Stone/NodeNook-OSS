import Foundation

/// Per-server SSH transport option. Applies strictly to the single server's OpenSSH subprocess
/// and NEVER modifies macOS global proxy, VPN, DNS, or system routing tables.
public enum SSHConnectionMethod: Equatable, Hashable, Sendable, Codable {
    case direct
    case socks5(host: String, port: UInt16)
    case httpProxy(host: String, port: UInt16)
    case jumpHost(user: String?, host: String, port: UInt16, hostKey: String? = nil)

    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case direct = "直连"
        case socks5 = "SOCKS5 代理"
        case httpProxy = "HTTP 代理"
        case jumpHost = "SSH 跳板机"
        public var id: String { rawValue }
    }

    public var kind: Kind {
        switch self {
        case .direct: .direct
        case .socks5: .socks5
        case .httpProxy: .httpProxy
        case .jumpHost: .jumpHost
        }
    }

    public var isDirect: Bool {
        if case .direct = self { return true }
        return false
    }

    public var shortLabel: String {
        switch self {
        case .direct:
            return L10n.text("直连")
        case .socks5(let host, let port):
            return "SOCKS5 · \(host):\(port)"
        case .httpProxy(let host, let port):
            return L10n.format("HTTP 代理 · %@:%@", String(host), String(port))
        case .jumpHost(let user, let host, let port, _):
            let prefix = user.map { "\($0)@" } ?? ""
            return L10n.format("跳板机 · %@%@:%@", String(prefix), String(host), String(port))
        }
    }

    /// Strictly validates host/port/user/hostKey characters so OpenSSH options can never be injected.
    public func validated() throws -> SSHConnectionMethod {
        switch self {
        case .direct:
            return .direct
        case .socks5(let rawHost, let port):
            let host = try Self.validateHost(rawHost, label: L10n.text("SOCKS5 代理地址"))
            guard port > 0 else { throw NodeNookError.configuration(L10n.text("SOCKS5 代理端口必须在 1–65535 之间。")) }
            return .socks5(host: host, port: port)
        case .httpProxy(let rawHost, let port):
            let host = try Self.validateHost(rawHost, label: L10n.text("HTTP 代理地址"))
            guard port > 0 else { throw NodeNookError.configuration(L10n.text("HTTP 代理端口必须在 1–65535 之间。")) }
            return .httpProxy(host: host, port: port)
        case .jumpHost(let rawUser, let rawHost, let port, let rawHostKey):
            let host = try Self.validateHost(rawHost, label: L10n.text("跳板机地址"))
            guard port > 0 else { throw NodeNookError.configuration(L10n.text("跳板机 SSH 端口必须在 1–65535 之间。")) }
            let user: String?
            if let rawUser {
                let cleaned = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
                user = cleaned.isEmpty ? nil : try Self.validateUser(cleaned)
            } else {
                user = nil
            }
            let validatedKey: String?
            if let rawHostKey {
                let trimmedKey = rawHostKey.trimmingCharacters(in: .whitespacesAndNewlines)
                validatedKey = trimmedKey.isEmpty ? nil : try SSHHostKey(trimmedKey).publicKey
            } else {
                validatedKey = nil
            }
            return .jumpHost(user: user, host: host, port: port, hostKey: validatedKey)
        }
    }

    /// Additional isolated `known_hosts` lines required by this connection method (e.g. pinned jump host key).
    public func knownHostsEntries() -> String {
        guard case .jumpHost(_, let host, let port, let rawKey) = self,
              let rawKey, let parsed = try? SSHHostKey(rawKey) else { return "" }
        if port == 22 {
            return "\(host) \(parsed.publicKey)\n[\(host)]:22 \(parsed.publicKey)\n"
        }
        return "[\(host)]:\(port) \(parsed.publicKey)\n"
    }

    /// Returns exact OpenSSH transport arguments.
    public func openSSHArguments() throws -> [String] {
        try openSSHArguments(knownHosts: nil, identityFile: nil, agentSocket: nil)
    }

    /// The bastion always uses strict host verification. An explicit pin uses
    /// the app's isolated file. Without a pin, OpenSSH uses its standard known-host files.
    public func openSSHArguments(knownHosts: URL?, identityFile: URL?, agentSocket: String?) throws -> [String] {
        let safe = try validated()
        switch safe {
        case .direct:
            return ["-o", "ProxyCommand=none", "-o", "ProxyJump=none"]
        case .socks5(let host, let port):
            return [
                "-o", "ProxyCommand=/usr/bin/nc -X 5 -x \(host):\(port) %h %p",
                "-o", "ProxyJump=none"
            ]
        case .httpProxy(let host, let port):
            return [
                "-o", "ProxyCommand=/usr/bin/nc -X connect -x \(host):\(port) %h %p",
                "-o", "ProxyJump=none"
            ]
        case .jumpHost(let user, let host, let port, let hostKey):
            var parts = [
                "/usr/bin/ssh", "-F", "/dev/null",
                "-o", "StrictHostKeyChecking=yes",
                "-o", "UpdateHostKeys=no",
                "-o", "VerifyHostKeyDNS=no",
                "-o", "BatchMode=yes",
                "-o", "PasswordAuthentication=no",
                "-o", "KbdInteractiveAuthentication=no",
                "-o", "GSSAPIAuthentication=no",
                "-o", "HostbasedAuthentication=no",
                "-o", "ForwardAgent=no",
                "-o", "ForwardX11=no",
                "-o", "AddKeysToAgent=no",
                "-o", "ConnectTimeout=10",
                "-o", "LogLevel=ERROR"
            ]
            if hostKey != nil {
                guard let knownHosts else { throw TunnelFailure.hostKey }
                try SSHFilePath.validate(knownHosts.path)
                parts += [
                    "-o", "HostKeyAlgorithms=ssh-ed25519",
                    "-o", Self.shellArgument(SSHFilePath.option("UserKnownHostsFile", knownHosts.path)),
                    "-o", "GlobalKnownHostsFile=/dev/null"
                ]
            }
            if let agentSocket {
                try SSHFilePath.validate(agentSocket)
                parts += ["-o", Self.shellArgument(SSHFilePath.option("IdentityAgent", agentSocket))]
            } else {
                parts += ["-o", "IdentityAgent=none"]
            }
            if let identityFile {
                try SSHFilePath.validate(identityFile.path)
                parts += ["-o", "IdentitiesOnly=yes", "-o", Self.shellArgument(SSHFilePath.option("IdentityFile", identityFile.path))]
            } else if agentSocket != nil {
                parts += ["-o", "IdentityFile=none"]
            }
            // Literal brackets enclose an IPv6 target after OpenSSH expands %h.
            parts += ["-p", String(port)]
            if let user { parts += ["-l", user] }
            parts += ["-W", "'[%h]:%p'", "--", host]
            return ["-o", "ProxyCommand=\(parts.joined(separator: " "))", "-o", "ProxyJump=none"]
        }
    }

    private static func shellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func validateHost(_ raw: String, label: String) throws -> String {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !host.isEmpty, host.count <= 253,
              host.unicodeScalars.allSatisfy(allowed.contains),
              !host.hasPrefix("-"), !host.hasPrefix("."), !host.contains("..") else {
            throw NodeNookError.configuration(L10n.format("%@格式无效，仅允许 IPv4 或标准域名，不能含协议、空格或特殊字符。", String(label)))
        }
        return host
    }

    private static func validateUser(_ raw: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard !raw.isEmpty, raw.count <= 32, !raw.hasPrefix("-"),
              raw.unicodeScalars.allSatisfy(allowed.contains) else {
            throw NodeNookError.configuration(L10n.text("跳板机用户名仅允许英文字母、数字、下划线和连字符，且不能以连字符开头。"))
        }
        return raw
    }

    // MARK: - Explicit Flat Codable Representation

    private enum CodingKeys: String, CodingKey {
        case type, host, port, user, hostKey
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "direct":
            self = .direct
        case "socks5":
            self = try .socks5(
                host: c.decode(String.self, forKey: .host),
                port: c.decode(UInt16.self, forKey: .port)
            ).validated()
        case "httpProxy":
            self = try .httpProxy(
                host: c.decode(String.self, forKey: .host),
                port: c.decode(UInt16.self, forKey: .port)
            ).validated()
        case "jumpHost":
            self = try .jumpHost(
                user: c.decodeIfPresent(String.self, forKey: .user),
                host: c.decode(String.self, forKey: .host),
                port: c.decode(UInt16.self, forKey: .port),
                hostKey: c.decodeIfPresent(String.self, forKey: .hostKey)
            ).validated()
        default:
            throw NodeNookError.configuration(L10n.format("不支持的 SSH 连接方式：%@", String(type)))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .direct:
            try c.encode("direct", forKey: .type)
        case .socks5(let host, let port):
            try c.encode("socks5", forKey: .type)
            try c.encode(host, forKey: .host)
            try c.encode(port, forKey: .port)
        case .httpProxy(let host, let port):
            try c.encode("httpProxy", forKey: .type)
            try c.encode(host, forKey: .host)
            try c.encode(port, forKey: .port)
        case .jumpHost(let user, let host, let port, let hostKey):
            try c.encode("jumpHost", forKey: .type)
            try c.encodeIfPresent(user, forKey: .user)
            try c.encode(host, forKey: .host)
            try c.encode(port, forKey: .port)
            try c.encodeIfPresent(hostKey, forKey: .hostKey)
        }
    }
}
