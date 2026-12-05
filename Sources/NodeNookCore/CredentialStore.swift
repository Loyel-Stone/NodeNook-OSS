import Foundation
import Security

/// Secret bytes never enter server JSON or diagnostic descriptions.
public struct ServerCredential: Equatable, Sendable, CustomStringConvertible {
    let bytes: Data
    public init(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 1024,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw MaintenanceError.invalidPassword }
        bytes = Data(value.utf8)
    }
    public var data: Data { bytes }
    public var description: String { "ServerCredential(<redacted>)" }
}

@MainActor
public protocol CredentialStore {
    func save(_ credential: ServerCredential, for account: UUID) throws
    func load(for account: UUID) throws -> ServerCredential?
    func loadForSSH(for account: UUID) async throws -> ServerCredential?
    func delete(for account: UUID) throws
}

public extension CredentialStore {
    func loadForSSH(for account: UUID) async throws -> ServerCredential? { try load(for: account) }
}

@MainActor
public final class MemoryCredentialStore: CredentialStore {
    private var values: [UUID: ServerCredential] = [:]
    public init() {}
    public func save(_ credential: ServerCredential, for account: UUID) { values[account] = credential }
    public func load(for account: UUID) -> ServerCredential? { values[account] }
    public func delete(for account: UUID) { values[account] = nil }
}

@MainActor
public final class KeychainCredentialStore: CredentialStore {
    public nonisolated static let service = "org.nodenook.public.ssh-password"
    private let session = SSHCredentialSession()
    public init() {}

    // No access group, iCloud sync, shared account, filesystem token, or production namespace.
    // The file-based macOS Keychain is used without requiring a provisioning profile.
    nonisolated func query(for account: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "server-" + account.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    public func save(_ credential: ServerCredential, for account: UUID) throws {
        clearSSHSession()
        let query = query(for: account)
        let update = [kSecValueData as String: credential.bytes]
        let result = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if result == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = credential.bytes
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw NodeNookError.credentialStore(added) }
        } else if result != errSecSuccess {
            throw NodeNookError.credentialStore(result)
        }
    }

    public func load(for account: UUID) throws -> ServerCredential? {
        try loadItem(for: account, includeKeychain: false)?.credential
    }

    public func loadForSSH(for account: UUID) async throws -> ServerCredential? {
        try await session.read(account) {
            // Only the first read waits for normal Keychain authorization.
            try await Task.detached { try self.loadItem(for: account, includeKeychain: true) }.value
        }
    }

    public func clearSSHSession() { session.clear() }

    private nonisolated func loadItem(for account: UUID, includeKeychain: Bool) throws -> SSHCredentialSession.Read? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecReturnRef as String] = includeKeychain
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NodeNookError.credentialStore(status) }
        let attributes = result as? [String: Any]
        let bytes = attributes?[kSecValueData as String] as? Data ?? result as? Data
        guard let bytes, let text = String(data: bytes, encoding: .utf8) else { throw NodeNookError.invalidResponse }
        let credential = try ServerCredential(text)
        if let item = attributes?[kSecValueRef as String] as CFTypeRef?,
           CFGetTypeID(item) == SecKeychainItemGetTypeID() {
            var keychain: SecKeychain?
            if SecKeychainItemCopyKeychain(item as! SecKeychainItem, &keychain) == errSecSuccess, let keychain {
                let source = FileKeychain(reference: keychain)
                return SSHCredentialSession.Read(credential: credential, canReuse: { source.isUnlocked })
            }
        }
        // If the source keychain cannot be verified, use this read once.
        return SSHCredentialSession.Read(credential: credential, canReuse: { false })
    }

    public func delete(for account: UUID) throws {
        clearSSHSession()
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NodeNookError.credentialStore(status)
        }
    }
}

// SecItemCopyMatching above uses the file-based macOS Keychain. Keep a reference
// to the item's own Keychain and fail closed if its lock status cannot be read.
private struct FileKeychain: @unchecked Sendable {
    let reference: SecKeychain
    var isUnlocked: Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(reference, &status) == errSecSuccess && status & kSecUnlockStateStatus != 0
    }
}

@MainActor final class SSHCredentialSession {
    struct Read: Sendable {
        let credential: ServerCredential
        let canReuse: @Sendable () -> Bool
    }

    private let lifetime: Duration
    private var recent: (account: UUID, value: Read, expires: ContinuousClock.Instant)?
    private var expiry: Task<Void, Never>?
    private var pending: [UUID: Task<ServerCredential?, Error>] = [:]

    init(lifetime: Duration = .seconds(300)) { self.lifetime = lifetime }

    func read(_ account: UUID, load: @escaping @MainActor () async throws -> Read?) async throws -> ServerCredential? {
        try Task.checkCancellation()
        if let recent, recent.account == account {
            if .now < recent.expires, recent.value.canReuse() { return recent.value.credential }
            dropRecent()
        }
        if let task = pending[account] {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        }
        let task = Task<ServerCredential?, Error> {
            defer { if !Task.isCancelled { pending[account] = nil } }
            let value = try await load()
            try Task.checkCancellation()
            if let value, value.canReuse() {
                dropRecent()
                recent = (account, value, .now.advanced(by: lifetime))
                expiry = Task { [weak self, lifetime] in
                    do { try await Task.sleep(for: lifetime) } catch { return }
                    self?.dropRecent()
                }
            }
            return value?.credential
        }
        pending[account] = task
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }

    func clear() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        dropRecent()
    }

    private func dropRecent() {
        expiry?.cancel()
        expiry = nil
        recent = nil
    }
}
