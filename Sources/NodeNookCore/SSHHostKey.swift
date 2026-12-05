import CryptoKit
import Darwin
import Foundation

/// Format validation and fingerprint only, never proof of identity. The owner
/// must verify through an independent trusted channel before pinning in the UI.
public struct SSHHostKey: Equatable, Codable, Sendable {
    public let publicKey: String
    public var fingerprint: String {
        let data = Data(base64Encoded: publicKey.split(separator: " ")[1].description)!
        return "SHA256:" + Data(SHA256.hash(data: data)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    public init(_ input: String) throws {
        let parts = input.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, parts[0] == "ssh-ed25519", input.count <= 1024,
              let wire = Data(base64Encoded: String(parts[1])), wire.count == 51,
              wire.prefix(19) == Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32]) else {
            throw NodeNookError.configuration(L10n.text("请粘贴经可信渠道核对的 ssh-ed25519 服务器公钥，不是私钥或指纹字符串。"))
        }
        publicKey = "ssh-ed25519 " + wire.base64EncodedString()
    }

    public init(from decoder: any Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(publicKey)
    }

    /// An observation from the network. Compare its fingerprint with a separate
    /// trusted source before using it in a pinned connection.
    public static func observe(address: String, port: UInt16, connectionMethod: SSHConnectionMethod = .direct,
                               identityFile: URL? = nil, agentSocket: String? = nil) async throws -> SSHHostKey {
        guard isIPAddress(address), port > 0 else {
            throw NodeNookError.configuration(L10n.text("请填写服务器 IP 地址和有效端口。"))
        }
        let scan = HostKeyScan(address: address, port: port)
        return try await withTaskCancellationHandler {
            let key = try await Task.detached {
                if connectionMethod.isDirect { return try scan.run() }
                return try scan.runThrough(connectionMethod, identityFile: identityFile, agentSocket: agentSocket)
            }.value
            try Task.checkCancellation()
            return key
        } onCancel: { scan.cancel() }
    }

    public func matchesConsoleFingerprint(_ input: String) -> Bool {
        fingerprint == input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolve a name once, before trust or credentials. Later connections
    /// use the displayed and pinned IP and cannot follow a DNS change.
    public static func resolveInitialEndpoint(_ input: String) async throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let literal = IPBytes(name) { return literal.text }
        guard name.utf8.count <= 253, name.split(separator: ".", omittingEmptySubsequences: false).count >= 2,
              name.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$"#,
                         options: .regularExpression) != nil else {
            throw NodeNookError.configuration(L10n.text("请输入 IP 地址或有效服务器域名。"))
        }
        let addresses = try await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var head: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(name, nil, &hints, &head) == 0, let head else { throw MaintenanceError.rejected }
            defer { freeaddrinfo(head) }
            var item: UnsafeMutablePointer<addrinfo>? = head
            var values = Set<PublicIP>()
            var count = 0
            while let entry = item {
                count += 1
                guard count <= 32 else { throw MaintenanceError.rejected }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &host, socklen_t(host.count),
                                  nil, 0, NI_NUMERICHOST) == 0,
                      let address = try? PublicIP(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
                else { throw MaintenanceError.rejected }
                values.insert(address)
                item = entry.pointee.ai_next
            }
            return values
        }.value
        try Task.checkCancellation()
        guard addresses.count == 1, let address = addresses.first else {
            throw NodeNookError.configuration(L10n.text("域名解析到多个地址。请选择安装目标的 IP 地址。"))
        }
        return address.address
    }

    static func isIPAddress(_ value: String) -> Bool {
        addressBytes(value) != nil
    }

    static func addressBytes(_ value: String) -> Data? {
        guard !value.utf8.contains(0) else { return nil }
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, value, &v4) == 1 { return withUnsafeBytes(of: v4) { Data($0) } }
        if inet_pton(AF_INET6, value, &v6) == 1 { return withUnsafeBytes(of: v6) { Data($0) } }
        return nil
    }

    static func scannedKey(_ output: Data, address: String, port: UInt16) throws -> SSHHostKey {
        let label = port == 22 ? address : "[\(address)]:\(port)"
        guard output.count <= 4096, let text = String(data: output, encoding: .ascii) else { throw MaintenanceError.hostKey }
        // OpenSSH may emit its banner as a known_hosts comment on stdout.
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
        guard lines.count == 1 else { throw MaintenanceError.hostKey }
        let fields = lines[0].split(whereSeparator: \.isWhitespace)
        guard fields.count == 3, fields[0] == label else { throw MaintenanceError.hostKey }
        return try SSHHostKey(fields[1...].joined(separator: " "))
    }
}

struct InitialSSHHostPins {
    let directory: URL

    func read(address: String, port: UInt16) throws -> SSHHostKey? {
        let path = try file(address: address, port: port)
        guard SSHIdentityFiles.exists(directory) else { return nil }
        try SSHIdentityFiles.directory(directory)
        guard SSHIdentityFiles.exists(path) else { return nil }
        let data = try SSHIdentityFiles.read(path, limit: 1024)
        let key = try SSHHostKey(String(decoding: data, as: UTF8.self))
        guard data == Data(key.publicKey.utf8) else { throw SSHIdentityError.invalidFile }
        return key
    }

    func confirm(address: String, port: UInt16, key: SSHHostKey, consoleFingerprint: String) throws {
        guard key.matchesConsoleFingerprint(consoleFingerprint) else { throw MaintenanceError.identityNotConfirmed }
        try save(address: address, port: port, key: key)
    }

    func save(address: String, port: UInt16, key: SSHHostKey) throws {
        let path = try file(address: address, port: port)
        if let pinned = try read(address: address, port: port) {
            guard pinned == key else { throw MaintenanceError.hostKey }
            return
        }
        try SSHIdentityFiles.directory(directory, create: true)
        try SSHIdentityFiles.writeNew(Data(key.publicKey.utf8), to: path)
    }

    private func file(address: String, port: UInt16) throws -> URL {
        guard let bytes = SSHHostKey.addressBytes(address), port > 0 else {
            throw NodeNookError.configuration(L10n.text("请填写服务器 IP 地址和有效端口。"))
        }
        return directory.appendingPathComponent(deviceDigest(bytes.base64EncodedString() + ":" + String(port)))
    }
}

private final class HostKeyScan: @unchecked Sendable {
    private let address: String
    private let port: UInt16
    private let child = Process()
    private let lock = NSLock()
    private var stopped: MaintenanceError?

    init(address: String, port: UInt16) { self.address = address; self.port = port }

    func cancel() { stop(.cancelled) }

    private func stop(_ reason: MaintenanceError) {
        lock.withLock {
            if stopped == nil { stopped = reason }
            if child.isRunning { child.terminate() }
        }
    }

    func run() throws -> SSHHostKey {
        let (status, bytes) = try run(executable: "/usr/bin/ssh-keyscan",
                                      arguments: ["-T", "4", "-t", "ed25519", "-p", String(port), address],
                                      diagnostic: false, timeout: 8)
        guard status == 0 else { throw NodeNookError.configuration(L10n.text("未能获取服务器指纹。请检查 IP、端口和 SSH 服务。")) }
        return try SSHHostKey.scannedKey(bytes, address: address, port: port)
    }

    func runThrough(_ connectionMethod: SSHConnectionMethod, identityFile: URL?, agentSocket: String?) throws -> SSHHostKey {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nodenook-observe-" + UUID().uuidString, isDirectory: true)
        try SSHIdentityFiles.directory(directory, create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let observation = directory.appendingPathComponent("observed")
        let bastionPins = directory.appendingPathComponent("bastion")
        try SSHFilePath.validate(observation.path)
        let method = try connectionMethod.validated()
        try SSHIdentityFiles.writeNew(Data(), to: observation)
        try SSHIdentityFiles.writeNew(Data(method.knownHostsEntries().utf8), to: bastionPins)
        var arguments = ["-F", "/dev/null", "-N", "-T",
            // This file is discarded on return. Only a later, separate connection uses the confirmed pin.
            "-o", "StrictHostKeyChecking=accept-new", "-o", "HostKeyAlgorithms=ssh-ed25519",
            "-o", SSHFilePath.option("UserKnownHostsFile", observation.path),
            "-o", "GlobalKnownHostsFile=/dev/null", "-o", "HashKnownHosts=no",
            "-o", "UpdateHostKeys=no", "-o", "VerifyHostKeyDNS=no", "-o", "CheckHostIP=no",
            "-o", "BatchMode=yes", "-o", "PubkeyAuthentication=no", "-o", "IdentityFile=none",
            "-o", "IdentityAgent=none", "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no",
            "-o", "GSSAPIAuthentication=no", "-o", "HostbasedAuthentication=no",
            "-o", "ConnectTimeout=10", "-o", "LogLevel=ERROR"]
        arguments += try method.openSSHArguments(knownHosts: bastionPins, identityFile: identityFile, agentSocket: agentSocket)
        arguments += ["-p", String(port), "-l", "nodenook-observe", "--", address]
        let (status, diagnostics) = try run(executable: "/usr/bin/ssh", arguments: arguments,
                                            diagnostic: true, timeout: 12)
        guard let bytes = try? SSHIdentityFiles.read(observation, limit: 4096) else {
            throw NodeNookError.ssh(TunnelFailure.classify(String(decoding: diagnostics, as: UTF8.self),
                                                           status: status, usesProxyOrJump: true))
        }
        return try SSHHostKey.scannedKey(bytes, address: address, port: port)
    }

    private func run(executable: String, arguments: [String], diagnostic: Bool, timeout: TimeInterval) throws -> (Int32, Data) {
        let output = Pipe()
        try lock.withLock {
            if let stopped { throw stopped }
            child.executableURL = URL(fileURLWithPath: executable)
            child.arguments = arguments
            child.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = diagnostic ? FileHandle.nullDevice : output
            child.standardError = diagnostic ? output : FileHandle.nullDevice
            do { try child.run() } catch { throw MaintenanceError.localTransport }
        }
        let timer = DispatchWorkItem { [self] in stop(.timeout) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel(); stop(.cancelled); child.waitUntilExit() }
        var bytes = Data()
        while let part = try output.fileHandleForReading.read(upToCount: 4096), !part.isEmpty {
            guard bytes.count + part.count <= 4096 else { throw MaintenanceError.hostKey }
            bytes.append(part)
        }
        child.waitUntilExit()
        if let stopped = lock.withLock({ stopped }) { throw stopped }
        return (child.terminationStatus, bytes)
    }
}

enum SSHFilePath {
    static func validate(_ path: String) throws {
        guard path.hasPrefix("/"), path.count <= 1024,
              !path.contains(where: { $0.isNewline || $0.isASCII && ($0.asciiValue! < 32 || $0.asciiValue! == 127) }),
              !path.contains(where: { "\"\\%$~".contains($0) }) else {
            throw NodeNookError.configuration(L10n.text("SSH 文件需要绝对路径，不能含换行、引号或路径展开符。可使用文件选择器。"))
        }
    }

    static func option(_ name: String, _ path: String) -> String {
        // OpenSSH parses -o values again; single quotes also have meaning there.
        // Double-quote every validated path so allowed punctuation stays literal.
        name + "=\"" + path + "\""
    }
}
