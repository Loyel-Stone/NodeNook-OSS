import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

public enum SSHIdentityError: Error, LocalizedError, Equatable {
    case refused, locked, collision, invalidFile, keychain(OSStatus), tool, binding, recovery, untrustedHelper
    public var errorDescription: String? {
        switch self {
        case .refused: L10n.text("请明确授权本次本地身份操作。")
        case .untrustedHelper: L10n.text("无法验证身份解锁助手的可信来源，已停止；不会向该程序交付口令。")
        case .locked: L10n.text("管理身份已锁定或授权到期，请重新解锁。")
        case .collision: L10n.text("身份或历史记录已存在；不会覆盖或自动生成替代身份。")
        case .invalidFile: L10n.text("身份文件缺失、损坏或权限不安全，已停止。")
        case .keychain: L10n.text("无法安全访问本次身份的钥匙串条目，未降级为明文保管。")
        case .tool: L10n.text("系统 OpenSSH 操作未完成，已停止；不会输出原始诊断或口令。")
        case .binding: L10n.text("公钥或服务器身份不匹配，已停止。")
        case .recovery: L10n.text("恢复口令错误或备份无效，未覆盖现有身份。")
        }
    }
}

public enum SSHIdentityRole: String, Codable, Sendable { case manager, `operator` }

struct SSHIdentityBinding: Codable, Equatable, Sendable {
    let schema: Int
    let nodeID: UUID
    let identityID: UUID
    let address: String
    let port: UInt16
    let user: String
    let hostKey: String
    let role: SSHIdentityRole
    init(nodeID: UUID, target: MaintenanceTarget, role: SSHIdentityRole) {
        schema = 1; self.nodeID = nodeID; identityID = UUID()
        address = target.address; port = target.port; user = target.user; hostKey = target.hostKey.publicKey; self.role = role
    }
    var target: MaintenanceTarget { get throws { try MaintenanceTarget(address: address, port: port, user: user, hostKey: SSHHostKey(hostKey), independentlyConfirmed: true) } }
    var slot: String { get throws { deviceDigest(nodeID.uuidString + "." + role.rawValue + "." + (try target.identity)) } }
    var comment: String { get throws { "NodeNook-SSH-v1:" + (try identityJSON(self)).base64EncodedString() } }
}
struct SSHIdentityRecord: Codable, Equatable, Sendable {
    let binding: SSHIdentityBinding
    let publicKey: String
    let encryptedSHA256: String
}
public struct SSHIdentityHandle: Sendable, Equatable {
    let record: SSHIdentityRecord
    public let identityFile: URL
    public var nodeID: UUID { record.binding.nodeID }
    public var role: SSHIdentityRole { record.binding.role }
    public var publicKey: String { record.publicKey }
    public var identityID: UUID { record.binding.identityID }
}

func identityJSON<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
}
func identityHash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
func identityHex(_ data: Data) -> String { identityHash(data).map { String(format: "%02x", $0) }.joined() }

enum SSHIdentityFiles {
    static func directory(_ url: URL, create: Bool = false) throws {
        guard url.isFileURL, url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw SSHIdentityError.invalidFile }
        if create { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_uid == geteuid(), s.st_mode & S_IFMT == S_IFDIR, s.st_mode & 0o777 == 0o700 else { throw SSHIdentityError.invalidFile }
    }
    static func read(_ url: URL, limit: Int = 16384) throws -> Data {
        try directory(url.deletingLastPathComponent())
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw SSHIdentityError.invalidFile }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & S_IFMT == S_IFREG,
              s.st_mode & 0o777 == 0o600, s.st_nlink == 1, s.st_size > 0, s.st_size <= limit else { throw SSHIdentityError.invalidFile }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try h.readToEnd(), data.count <= limit else { throw SSHIdentityError.invalidFile }
        return data
    }
    static func writeNew(_ data: Data, to url: URL) throws {
        try directory(url.deletingLastPathComponent())
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SSHIdentityError.collision }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try h.write(contentsOf: data); try h.synchronize(); try h.close()
        try sync(url.deletingLastPathComponent())
    }
    static func sync(_ directory: URL) throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw SSHIdentityError.invalidFile }; defer { close(fd) }
        guard fsync(fd) == 0 else { throw SSHIdentityError.invalidFile }
    }
    static func exists(_ url: URL) -> Bool { var s = stat(); return lstat(url.path, &s) == 0 || errno != ENOENT }
    /// Inspect only the public envelope. OpenSSH performs all actual cryptography.
    static func encryptedEnvelope(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8), data.count <= 16384 else { throw SSHIdentityError.invalidFile }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----", lines.last == "-----END OPENSSH PRIVATE KEY-----",
              let raw = Data(base64Encoded: lines.dropFirst().dropLast().joined()), raw.starts(with: Data("openssh-key-v1\0".utf8)) else { throw SSHIdentityError.invalidFile }
        var p = 15
        func number() throws -> Int {
            guard p + 4 <= raw.count else { throw SSHIdentityError.invalidFile }
            let n = raw[p..<p+4].reduce(0) { $0 << 8 | Int($1) }; p += 4; return n
        }
        func field() throws -> Data {
            let n = try number(); guard n <= 8192, p + n <= raw.count else { throw SSHIdentityError.invalidFile }
            defer { p += n }; return raw.subdata(in: p..<p+n)
        }
        guard try field() == Data("aes256-gcm@openssh.com".utf8), try field() == Data("bcrypt".utf8) else { throw SSHIdentityError.invalidFile }
        let options = try field()
        guard options.count == 24, options.prefix(4) == Data([0,0,0,16]),
              (64...256).contains(options.suffix(4).reduce(0) { $0 << 8 | Int($1) }), try number() == 1 else { throw SSHIdentityError.invalidFile }
        let publicBlob = try field(), cipher = try field()
        guard publicBlob.count == 51, !cipher.isEmpty, raw.count - p == 16 else { throw SSHIdentityError.invalidFile }
        return try SSHHostKey("ssh-ed25519 " + publicBlob.base64EncodedString()).publicKey
    }
}

/// No secret appears in argv, environment or diagnostic output. OpenSSH accepts passphrases on anonymous stdin.
enum SSHIdentityKeygen {
    static func run(_ arguments: [String], input lines: [Data]) async throws -> String {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try runBlocking(arguments, input: lines) }
        return try await withTaskCancellationHandler {
            let output = try await worker.value
            try Task.checkCancellation()
            return output
        } onCancel: { worker.cancel() }
    }
    private static func runBlocking(_ arguments: [String], input lines: [Data]) throws -> String {
        try Task.checkCancellation()
        let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"); p.arguments = arguments
        p.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        let timer = DispatchSource.makeTimerSource(queue: .global()); timer.schedule(deadline: .now() + 15)
        timer.setEventHandler { if p.isRunning { p.terminate() } }; timer.resume()
        var payload = Data(); for line in lines { payload.append(line); payload.append(10) }
        defer { payload.resetBytes(in: 0..<payload.count); timer.cancel() }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw SSHIdentityError.tool }
        // Fill the anonymous pipe BEFORE spawning keygen. Otherwise a parent exit
        // between spawn and write could present EOF as an empty new passphrase.
        let atomicLimit = fpathconf(input.fileHandleForWriting.fileDescriptor, _PC_PIPE_BUF)
        guard atomicLimit > 0, payload.count <= atomicLimit else { throw SSHIdentityError.tool }
        defer { try? input.fileHandleForReading.close(); try? input.fileHandleForWriting.close() }
        do { try input.fileHandleForWriting.write(contentsOf: payload); try input.fileHandleForWriting.close() }
        catch { throw SSHIdentityError.tool }
        try Task.checkCancellation()
        try p.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        let diagnostic = errors.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        try Task.checkCancellation()
        guard p.terminationStatus == 0, result.count <= 4096, diagnostic.count <= 4096, let text = String(data: result, encoding: .utf8) else { throw SSHIdentityError.tool }
        return text
    }
}

@MainActor public protocol SSHIdentityCredentialStore {
    func add(_ data: Data, account: String) throws
    func addIdentity(_ data: Data, account: String) async throws
    func load(account: String) throws -> Data?
    func loadIdentity(account: String) async throws -> Data?
    func delete(account: String) throws
}
public extension SSHIdentityCredentialStore {
    func addIdentity(_ data: Data, account: String) async throws { try add(data, account: account) }
    func loadIdentity(account: String) async throws -> Data? { try load(account: account) }
}
@MainActor public final class MemorySSHIdentityCredentialStore: SSHIdentityCredentialStore {
    private var entries: [String: Data] = [:]
    public init() {}
    public func add(_ data: Data, account: String) throws { guard entries[account] == nil else { throw SSHIdentityError.collision }; entries[account] = data }
    public func load(account: String) -> Data? { entries[account] }
    public func delete(account: String) { entries[account] = nil }
}
@MainActor public struct KeychainSSHIdentityCredentialStore: SSHIdentityCredentialStore {
    public static let service = "org.nodenook.public.ssh-identity"
    let namespace: String
    public init() { namespace = Self.service }
    init(testNamespace: String) throws {
        guard testNamespace.hasPrefix(Self.service + ".test-"), UUID(uuidString: String(testNamespace.dropFirst((Self.service + ".test-").count))) != nil else { throw SSHIdentityError.refused }
        namespace = testNamespace
    }
    func query(_ account: String) -> [String: Any] {
        Self.query(account, namespace: namespace)
    }
    nonisolated private static func query(_ account: String, namespace: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: namespace,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: false]
    }
    public func add(_ data: Data, account: String) throws {
        try Self.write(data, account: account, namespace: namespace)
    }
    public func addIdentity(_ data: Data, account: String) async throws {
        let namespace = namespace
        try await Task.detached {
            try Self.write(data, account: account, namespace: namespace)
        }.value
    }
    nonisolated private static func write(_ data: Data, account: String, namespace: String) throws {
        var q = query(account, namespace: namespace); q[kSecValueData as String] = data
        // File-based macOS Keychain: encrypted by the OS, local-only and caller ACL.
        // Do not claim iOS accessibility classes or silently fall back from another backend.
        var access: SecAccess?
        let status = SecAccessCreate("NodeNook protected SSH identity" as CFString, nil, &access)
        guard status == errSecSuccess, let access else { throw SSHIdentityError.keychain(status) }
        q[kSecAttrAccess as String] = access
        let s = SecItemAdd(q as CFDictionary, nil); guard s == errSecSuccess else { throw SSHIdentityError.keychain(s) }
    }
    public func load(account: String) throws -> Data? {
        try Self.read(account, namespace: namespace)
    }
    public func loadIdentity(account: String) async throws -> Data? {
        let namespace = namespace
        return try await Task.detached { try Self.read(account, namespace: namespace) }.value
    }
    nonisolated private static func read(_ account: String, namespace: String) throws -> Data? {
        var q = query(account, namespace: namespace); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext(); context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var value: CFTypeRef?; let s = SecItemCopyMatching(q as CFDictionary, &value)
        if s == errSecItemNotFound { return nil }; guard s == errSecSuccess, let data = value as? Data else { throw SSHIdentityError.keychain(s) }; return data
    }
    public func delete(account: String) throws {
        let s = SecItemDelete(query(account) as CFDictionary); guard s == errSecSuccess || s == errSecItemNotFound else { throw SSHIdentityError.keychain(s) }
    }
}

/// Bounded in-memory session cache around a backing SSHIdentityCredentialStore.
/// Eliminates redundant macOS Keychain reads across repeated unlocks within one app session,
/// without weakening Keychain ACLs or persisting secrets. Cached bytes are zeroed on delete, invalidate, clear, or deinit.
@MainActor public final class SessionSSHIdentityCredentialStore: SSHIdentityCredentialStore {
    private final class Entry: @unchecked Sendable {
        var data: Data
        let expiresAt: Date
        init(data: Data, expiresAt: Date) { self.data = data; self.expiresAt = expiresAt }
        deinit { zero() }
        func zero() {
            if !data.isEmpty { data.resetBytes(in: 0..<data.count) }
            data = Data()
        }
    }

    private let backing: any SSHIdentityCredentialStore
    private let ttl: TimeInterval
    private let now: @MainActor () -> Date
    private var cache: [String: Entry] = [:]
    private var invalidation = UUID()

    public init(backing: any SSHIdentityCredentialStore = KeychainSSHIdentityCredentialStore(),
                ttl: TimeInterval = 1800,
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.backing = backing
        self.ttl = max(60, min(ttl, 3600))
        self.now = now
    }

    public func add(_ data: Data, account: String) throws {
        try backing.add(data, account: account)
        cache[account]?.zero()
        cache[account] = Entry(data: Data(data), expiresAt: now().addingTimeInterval(ttl))
    }

    public func addIdentity(_ data: Data, account: String) async throws {
        try await backing.addIdentity(data, account: account)
        cache[account]?.zero()
        cache[account] = Entry(data: Data(data), expiresAt: now().addingTimeInterval(ttl))
    }

    public func load(account: String) throws -> Data? {
        let current = now()
        if let entry = cache[account], entry.expiresAt > current {
            return Data(entry.data)
        }
        cache.removeValue(forKey: account)?.zero()
        guard let loaded = try backing.load(account: account) else { return nil }
        cache[account] = Entry(data: Data(loaded), expiresAt: current.addingTimeInterval(ttl))
        return loaded
    }

    public func loadIdentity(account: String) async throws -> Data? {
        if let entry = cache[account], entry.expiresAt > now() { return Data(entry.data) }
        cache.removeValue(forKey: account)?.zero()
        let current = invalidation
        guard var loaded = try await backing.loadIdentity(account: account) else { return nil }
        guard !Task.isCancelled, current == invalidation else {
            loaded.resetBytes(in: 0..<loaded.count)
            throw SSHIdentityError.locked
        }
        cache[account] = Entry(data: Data(loaded), expiresAt: now().addingTimeInterval(ttl))
        return loaded
    }

    public func delete(account: String) throws {
        invalidate(account: account)
        try backing.delete(account: account)
    }

    public func invalidate(account: String) {
        invalidation = UUID()
        cache.removeValue(forKey: account)?.zero()
    }

    public func clear() {
        invalidation = UUID()
        for entry in cache.values { entry.zero() }
        cache.removeAll()
    }
}

/// One explicit unlock, at most five minutes. No plaintext key file or local agent.
public final class SSHIdentityLease: @unchecked Sendable, Equatable {
    public static func == (a: SSHIdentityLease, b: SSHIdentityLease) -> Bool { a === b }
    public let handle: SSHIdentityHandle
    let helperIdentity: TrustedAskpassHelper
    var helper: URL { helperIdentity.url }
    private let secret: MaintenanceSecret
    private let lock = NSLock()
    private let expires: Date
    private let deadline: ContinuousClock.Instant
    private var closed = false
    private var children: [UUID: @Sendable () -> Void] = [:]
    private var expiry: Task<Void, Never>?
    init(handle: SSHIdentityHandle, helper: TrustedAskpassHelper, secret: MaintenanceSecret, lifetime: TimeInterval = 300) {
        self.handle = handle; self.helperIdentity = helper; self.secret = secret
        expires = Date().addingTimeInterval(min(300,lifetime)); deadline = .now.advanced(by: .seconds(min(300,lifetime)))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(300,lifetime))) } catch { return }
            self?.close()
        }
    }
    func require(target: MaintenanceTarget, role: SSHIdentityRole, nodeID: UUID? = nil) throws {
        lock.lock(); let valid = !closed && Date() < expires && ContinuousClock.now < deadline; lock.unlock()
        guard valid else { throw SSHIdentityError.locked }
        guard handle.role == role, nodeID == nil || nodeID == handle.nodeID, try handle.record.binding.target == target,
              identityHex(try SSHIdentityFiles.read(handle.identityFile)) == handle.record.encryptedSHA256 else { throw SSHIdentityError.binding }
    }
    func broker(directory: URL) throws -> OneTimePasswordBroker {
        try helperIdentity.revalidate()
        return try OneTimePasswordBroker(directory: directory, secret: MaintenanceSecret(copying: secret), trustedIdentity: helperIdentity)
    }
    func attach(_ child: Process) throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        guard !closed, Date() < expires, ContinuousClock.now < deadline else { throw SSHIdentityError.locked }
        let id = UUID(); children[id] = { if child.isRunning { child.terminate() } }; return id
    }
    func detach(_ id: UUID) { lock.lock(); children[id] = nil; lock.unlock() }
    public func close() {
        lock.lock(); guard !closed else { lock.unlock(); return }; closed = true
        let callbacks = Array(children.values); children.removeAll(); lock.unlock()
        expiry?.cancel(); secret.clear(); for callback in callbacks { callback() }
    }
    deinit { close() }
}

@MainActor public final class SSHIdentityVault {
    public let directory: URL
    private let credentials: any SSHIdentityCredentialStore
    private let isolatedQAHelper: TrustedAskpassHelper?
    private final class WeakLease: @unchecked Sendable { weak var value: SSHIdentityLease?; init(_ value: SSHIdentityLease) { self.value = value } }
    private var leases: [UUID: WeakLease] = [:]
    private var unlockEpoch = UUID()
    public init(directory: URL, credentials: any SSHIdentityCredentialStore = KeychainSSHIdentityCredentialStore()) {
        self.directory = directory; self.credentials = credentials; isolatedQAHelper = nil
    }
    // Not exposed to the ordinary App, persistent configuration or environment.
    init(directory: URL, credentials: any SSHIdentityCredentialStore, isolatedQAHelper: TrustedAskpassHelper) {
        self.directory = directory; self.credentials = credentials; self.isolatedQAHelper = isolatedQAHelper
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        try SSHIdentityFiles.directory(directory, create: true)
        let path = directory.appendingPathComponent("vault.lock")
        if !SSHIdentityFiles.exists(path) { try SSHIdentityFiles.writeNew(Data([0]), to: path) }
        _ = try SSHIdentityFiles.read(path)
        let fd = Darwin.open(path.path, O_RDWR | O_NOFOLLOW); guard fd >= 0 else { throw SSHIdentityError.invalidFile }; defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw SSHIdentityError.collision }
        return try action()
    }
    private func lockedAsync<T>(_ action: () async throws -> T) async throws -> T {
        try SSHIdentityFiles.directory(directory, create: true)
        let path = directory.appendingPathComponent("vault.lock")
        if !SSHIdentityFiles.exists(path) { try SSHIdentityFiles.writeNew(Data([0]), to: path) }
        _ = try SSHIdentityFiles.read(path)
        let fd = Darwin.open(path.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SSHIdentityError.invalidFile }; defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw SSHIdentityError.collision }
        return try await action()
    }
    private func account(_ binding: SSHIdentityBinding) throws -> String { try binding.slot }
    private func reserve(_ binding: SSHIdentityBinding) throws -> URL {
        let slot = try binding.slot
        guard try credentials.load(account: slot) == nil else { throw SSHIdentityError.collision }
        let claim = directory.appendingPathComponent(slot + ".claim")
        guard !SSHIdentityFiles.exists(claim) else { throw SSHIdentityError.collision }
        // Permanent tombstone: a missing key/partial generation is never treated as new.
        try SSHIdentityFiles.writeNew(try identityJSON(binding), to: claim)
        let folder = directory.appendingPathComponent(slot, isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 else { throw SSHIdentityError.collision }
        try SSHIdentityFiles.sync(directory); return folder
    }
    private func randomSecret() throws -> MaintenanceSecret {
        var bytes = Data(count: 32)
        let s = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard s == errSecSuccess else { throw SSHIdentityError.refused }; defer { bytes.resetBytes(in: 0..<bytes.count) }
        return try MaintenanceSecret(bytes.base64EncodedString())
    }
    private func finish(_ binding: SSHIdentityBinding, folder: URL, secret: MaintenanceSecret) async throws -> SSHIdentityHandle {
        let key = folder.appendingPathComponent("identity")
        let raw = try SSHIdentityFiles.read(key); let publicKey = try SSHIdentityFiles.encryptedEnvelope(raw)
        let authenticated = try await SSHIdentityKeygen.run(["-y","-f",key.path], input: [secret.bytes()]).trimmingCharacters(in: .newlines)
        guard authenticated == publicKey + " " + (try binding.comment) else { throw SSHIdentityError.binding }
        let record = SSHIdentityRecord(binding: binding, publicKey: publicKey, encryptedSHA256: identityHex(raw))
        let recordData = try identityJSON(record)
        var payload = identityHash(raw); payload.append(identityHash(recordData)); payload.append(try secret.bytes())
        defer { payload.resetBytes(in: 0..<payload.count) }
        let slot = try account(binding)
        try Task.checkCancellation()
        try await credentials.addIdentity(payload, account: slot)
        do {
            try Task.checkCancellation()
            try SSHIdentityFiles.writeNew(recordData, to: folder.appendingPathComponent("record.json"))
            return SSHIdentityHandle(record: record, identityFile: key)
        } catch { try? credentials.delete(account: slot); throw error }
    }
    public func generate(nodeID: UUID, target: MaintenanceTarget, role: SSHIdentityRole, authorized: Bool) async throws -> SSHIdentityHandle {
        guard authorized else { throw SSHIdentityError.refused }; try Task.checkCancellation()
        return try await lockedAsync {
            let binding = SSHIdentityBinding(nodeID: nodeID, target: target, role: role)
            let folder = try reserve(binding), key = folder.appendingPathComponent("identity")
            let secret = try randomSecret(); defer { secret.clear() }
            do {
                _ = try await SSHIdentityKeygen.run(["-q","-t","ed25519","-a","64","-Z","aes256-gcm@openssh.com","-C",binding.comment,"-f",key.path], input: [secret.bytes(),secret.bytes()])
                guard chmod(key.path,0o600)==0, chmod(key.appendingPathExtension("pub").path,0o600)==0 else { throw SSHIdentityError.invalidFile }
                return try await finish(binding, folder: folder, secret: secret)
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }
    }
    public func open(nodeID: UUID, target: MaintenanceTarget, role: SSHIdentityRole) throws -> SSHIdentityHandle {
        try locked {
            let expected = SSHIdentityBinding(nodeID: nodeID, target: target, role: role), slot = try expected.slot
            let folder = directory.appendingPathComponent(slot)
            let record = try JSONDecoder().decode(SSHIdentityRecord.self, from: SSHIdentityFiles.read(folder.appendingPathComponent("record.json")))
            let claimed = try JSONDecoder().decode(SSHIdentityBinding.self, from: SSHIdentityFiles.read(directory.appendingPathComponent(slot + ".claim")))
            guard claimed == record.binding, record.binding.schema == 1, record.binding.nodeID == nodeID, record.binding.role == role,
                  try record.binding.target == target else { throw SSHIdentityError.binding }
            let key = folder.appendingPathComponent("identity"), data = try SSHIdentityFiles.read(key)
            guard identityHex(data)==record.encryptedSHA256, try SSHIdentityFiles.encryptedEnvelope(data)==record.publicKey else { throw SSHIdentityError.binding }
            return SSHIdentityHandle(record: record, identityFile: key)
        }
    }
    private func secret(_ handle: SSHIdentityHandle) async throws -> MaintenanceSecret {
        let current = try open(nodeID: handle.nodeID, target: handle.record.binding.target, role: handle.role)
        guard current == handle, var value = try await credentials.loadIdentity(account: account(handle.record.binding)) else { throw SSHIdentityError.locked }
        defer { value.resetBytes(in: 0..<value.count) }
        try Task.checkCancellation()
        guard value.count > 64 else { throw SSHIdentityError.locked }
        guard value.prefix(32)==identityHash(try SSHIdentityFiles.read(handle.identityFile)), value[32..<64]==identityHash(try identityJSON(handle.record)),
              let text = String(data: value.dropFirst(64), encoding: .utf8) else { throw SSHIdentityError.binding }
        return try MaintenanceSecret(text)
    }
    public func verifyUnlockHelper(_ helper: URL) throws { _ = try verifiedHelper(helper) }
    private func verifiedHelper(_ helper: URL) throws -> TrustedAskpassHelper {
        if let isolatedQAHelper {
            guard helper == isolatedQAHelper.url else { throw SSHIdentityError.untrustedHelper }
            try isolatedQAHelper.revalidate(); return isolatedQAHelper
        }
        return try TrustedAskpassHelper.production(helper)
    }
    public func unlock(_ handle: SSHIdentityHandle, helper: URL, authorized: Bool) async throws -> SSHIdentityLease {
        guard authorized else { throw SSHIdentityError.refused }; try Task.checkCancellation()
        let epoch = unlockEpoch
        let helperIdentity = try verifiedHelper(helper)
        let value = try await secret(handle)
        do {
            let actual = try await SSHIdentityKeygen.run(["-y","-f",handle.identityFile.path], input: [value.bytes()]).trimmingCharacters(in: .newlines)
            guard actual == handle.publicKey + " " + (try handle.record.binding.comment) else { throw SSHIdentityError.binding }
            guard epoch == unlockEpoch, !Task.isCancelled else { throw SSHIdentityError.locked }
            leases[handle.identityID]?.value?.close()
            let lease = SSHIdentityLease(handle: handle, helper: helperIdentity, secret: value)
            leases[handle.identityID] = WeakLease(lease); return lease
        } catch { value.clear(); throw error }
    }
    public func backup(_ handle: SSHIdentityHandle, to output: URL, recoveryPassword: String, confirmation: String, authorized: Bool) async throws {
        guard authorized else { throw SSHIdentityError.refused }; try Task.checkCancellation()
        guard recoveryPassword == confirmation, recoveryPassword.count >= 16, recoveryPassword.utf8.count <= 128,
              Set(recoveryPassword.lowercased()).count >= 8 else { throw SSHIdentityError.recovery }
        let old = try await secret(handle), recovery = try MaintenanceSecret(recoveryPassword)
        defer { old.clear(); recovery.clear() }
        try SSHIdentityFiles.directory(output.deletingLastPathComponent())
        guard !SSHIdentityFiles.exists(output) else { throw SSHIdentityError.collision }
        let staging = output.deletingLastPathComponent().appendingPathComponent(".backup-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try SSHIdentityFiles.writeNew(SSHIdentityFiles.read(handle.identityFile), to: staging)
        _ = try await SSHIdentityKeygen.run(["-p","-a","64","-Z","aes256-gcm@openssh.com","-f",staging.path], input: [old.bytes(),recovery.bytes(),recovery.bytes()])
        let raw = try SSHIdentityFiles.read(staging)
        guard try SSHIdentityFiles.encryptedEnvelope(raw)==handle.publicKey,
              try await SSHIdentityKeygen.run(["-y","-f",staging.path], input: [recovery.bytes()]).trimmingCharacters(in:.newlines)==handle.publicKey+" "+handle.record.binding.comment else { throw SSHIdentityError.recovery }
        // link publishes a complete file without ever replacing an existing path.
        guard link(staging.path,output.path)==0 else { throw SSHIdentityError.collision }
        try FileManager.default.removeItem(at: staging); try SSHIdentityFiles.sync(output.deletingLastPathComponent())
    }
    public func inspectBackup(_ backup: URL, recoveryPassword: String) async throws -> SSHIdentityRecoveryInfo {
        let raw = try SSHIdentityFiles.read(backup), publicKey = try SSHIdentityFiles.encryptedEnvelope(raw)
        let recovery = try MaintenanceSecret(recoveryPassword); defer { recovery.clear() }
        let output: String
        do { output = try await SSHIdentityKeygen.run(["-y","-f",backup.path], input: [recovery.bytes()]).trimmingCharacters(in:.newlines) }
        catch { throw SSHIdentityError.recovery }
        let prefix = publicKey + " NodeNook-SSH-v1:"
        guard output.hasPrefix(prefix), let bytes = Data(base64Encoded:String(output.dropFirst(prefix.count))),
              let binding = try? JSONDecoder().decode(SSHIdentityBinding.self,from:bytes), binding.schema == 1,
              try binding.comment == String(output.dropFirst((publicKey+" ").count)) else { throw SSHIdentityError.binding }
        return SSHIdentityRecoveryInfo(nodeID: binding.nodeID, role: binding.role, target: try binding.target)
    }
    public func restore(from backup: URL, recoveryPassword: String, nodeID: UUID, target: MaintenanceTarget, role: SSHIdentityRole, authorized: Bool) async throws -> SSHIdentityHandle {
        guard authorized else { throw SSHIdentityError.refused }; try Task.checkCancellation()
        let raw = try SSHIdentityFiles.read(backup); let publicKey = try SSHIdentityFiles.encryptedEnvelope(raw)
        let recovery = try MaintenanceSecret(recoveryPassword); defer { recovery.clear() }
        // Decrypt only inside OpenSSH memory; stdout contains authenticated PUBLIC material.
        let output: String
        do { output = try await SSHIdentityKeygen.run(["-y","-f",backup.path], input: [recovery.bytes()]).trimmingCharacters(in:.newlines) }
        catch { throw SSHIdentityError.recovery }
        let prefix=publicKey+" NodeNook-SSH-v1:"
        guard output.hasPrefix(prefix), let bytes=Data(base64Encoded:String(output.dropFirst(prefix.count))),
              let binding=try? JSONDecoder().decode(SSHIdentityBinding.self,from:bytes), binding.schema==1,
              binding.nodeID==nodeID, binding.role==role, try binding.target==target,
              try binding.comment==String(output.dropFirst((publicKey+" ").count)) else { throw SSHIdentityError.binding }
        return try await lockedAsync {
            let folder=try reserve(binding), key=folder.appendingPathComponent("identity")
            let fresh=try randomSecret(); defer { fresh.clear() }
            do {
                try SSHIdentityFiles.writeNew(raw,to:key)
                _ = try await SSHIdentityKeygen.run(["-p","-a","64","-Z","aes256-gcm@openssh.com","-f",key.path],input:[recovery.bytes(),fresh.bytes(),fresh.bytes()])
                return try await finish(binding,folder:folder,secret:fresh)
            } catch { try? FileManager.default.removeItem(at:folder);throw error }
        }
    }
    /// Exact handle only; leaves the claim tombstone. No enumeration or automatic replacement.
    public func delete(_ handle: SSHIdentityHandle, authorized: Bool) throws {
        guard authorized else { throw SSHIdentityError.refused }
        unlockEpoch = UUID()
        _ = try open(nodeID:handle.nodeID,target:handle.record.binding.target,role:handle.role)
        leases[handle.identityID]?.value?.close(); leases[handle.identityID] = nil
        try credentials.delete(account:account(handle.record.binding))
        try FileManager.default.removeItem(at:handle.identityFile.deletingLastPathComponent())
    }
    public func lockAll() { unlockEpoch = UUID(); for lease in leases.values { lease.value?.close() }; leases.removeAll() }
    deinit { for lease in leases.values { lease.value?.close() } }
}

public struct SSHIdentityRecoveryInfo: Sendable {
    public let nodeID: UUID
    public let role: SSHIdentityRole
    public let target: MaintenanceTarget
}
