import Foundation
import Security
import Testing
@testable import NodeNookCore

@MainActor private final class FailingMetadataStorage: NodeConfigurationStorage {
    var nodes: [NodeConfiguration]
    var failSave = false
    init(_ nodes: [NodeConfiguration]) { self.nodes = nodes }
    func load() throws -> [NodeConfiguration]? { nodes }
    func save(_ configurations: [NodeConfiguration]) throws {
        if failSave { throw NodeNookError.storage("synthetic persistence failure") }
        nodes = configurations
    }
}

@MainActor private final class ForbiddenCredentialAccess: CredentialStore {
    enum UnexpectedAccess: Error { case credential }
    private(set) var touches = 0
    func save(_ credential: ServerCredential, for account: UUID) throws {
        touches += 1; throw UnexpectedAccess.credential
    }
    func load(for account: UUID) throws -> ServerCredential? {
        touches += 1; throw UnexpectedAccess.credential
    }
    func delete(for account: UUID) throws {
        touches += 1; throw UnexpectedAccess.credential
    }
}

@MainActor private final class PromptingCredentialStore: CredentialStore {
    var allowReads = false
    private(set) var reads = 0
    func save(_ credential: ServerCredential, for account: UUID) throws {}
    func load(for account: UUID) throws -> ServerCredential? {
        reads += 1
        guard allowReads else { throw NodeNookError.credentialStore(errSecUserCanceled) }
        return try ServerCredential("synthetic-approved")
    }
    func delete(for account: UUID) throws {}
}

@Suite("Public store credential binding and rollback")
@MainActor struct PublicStoreTests {
    private func node() throws -> NodeConfiguration {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(7), count: 32))
        return try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshHostKey: "ssh-ed25519 " + wire.base64EncodedString())
    }
    @Test func authorizedSSHSessionReusesOnlyRecentUnlockedCredential() async throws {
        let account = UUID()
        let another = UUID()
        let credential = try ServerCredential("synthetic-session-value")
        let session = SSHCredentialSession()
        var reads = 0
        let load: @MainActor () async throws -> SSHCredentialSession.Read? = {
            reads += 1
            return .init(credential: credential, canReuse: { true })
        }
        #expect(try await session.read(account, load: load) == credential)
        #expect(try await session.read(account, load: load) == credential)
        #expect(reads == 1)
        #expect(try await session.read(another, load: load) == credential)
        #expect(try await session.read(account, load: load) == credential)
        #expect(reads == 3)
        session.clear()
        #expect(try await session.read(account, load: load) == credential)
        #expect(reads == 4)

        let expired = SSHCredentialSession(lifetime: .zero)
        #expect(try await expired.read(account, load: load) == credential)
        #expect(try await expired.read(account, load: load) == credential)
        #expect(reads == 6)

        session.clear()
        let unverifiable: @MainActor () async throws -> SSHCredentialSession.Read? = {
            reads += 1
            return .init(credential: credential, canReuse: { false })
        }
        #expect(try await session.read(account, load: unverifiable) == credential)
        #expect(try await session.read(account, load: unverifiable) == credential)
        #expect(reads == 8)
    }

    @Test func cancelledKeychainAuthorizationDoesNotRetryOrPopulateSession() async throws {
        let session = SSHCredentialSession()
        let account = UUID()
        var reads = 0
        do {
            _ = try await session.read(account) {
                reads += 1
                throw NodeNookError.credentialStore(errSecUserCanceled)
            }
            Issue.record("Expected the Keychain cancellation to propagate")
        } catch NodeNookError.credentialStore(let status) {
            #expect(status == errSecUserCanceled)
        }
        #expect(reads == 1)

        let replacement = try ServerCredential("synthetic-after-cancel")
        let value = try await session.read(account) {
            reads += 1
            return .init(credential: replacement, canReuse: { true })
        }
        #expect(value == replacement)
        #expect(reads == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NODENOOK_TEST_LOCAL_KEYCHAIN"] == "1"))
    func syntheticKeychainReplacementAndDeletionInvalidateSSHSession() async throws {
        let account = UUID()
        let store = KeychainCredentialStore()
        let before = try ServerCredential("synthetic-keychain-before")
        let after = try ServerCredential("synthetic-keychain-after")
        try store.save(before, for: account)
        defer { try? store.delete(for: account) }
        #expect(try await store.loadForSSH(for: account) == before)

        try store.save(after, for: account)
        #expect(try await store.loadForSSH(for: account) == after)
        try store.delete(for: account)
        #expect(try await store.loadForSSH(for: account) == nil)
    }

    @Test func deniedKeychainReadPausesAutomaticRefreshUntilExplicitAuthorization() async throws {
        let server = try node()
        let credentials = PromptingCredentialStore()
        let store = NodeStore(storage: FailingMetadataStorage([server]), credentials: credentials) { _, _, password, writes, _ in
            #expect(password == Data("synthetic-approved".utf8))
            #expect(!writes)
            return Data(#"{"schema":1,"success":false,"outcome":"rejected"}"#.utf8)
        }
        await store.refresh(server)
        #expect(credentials.reads == 1)
        for _ in 0..<3 { await store.refresh(server, automatic: true) }
        #expect(credentials.reads == 1)

        credentials.allowReads = true
        await store.refresh(server)
        await store.refresh(server, automatic: true)
        #expect(credentials.reads == 3)
    }

    @Test func targetChangesRequireNewPassword() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original]), credentials = MemoryCredentialStore()
        let secret = try ServerCredential("synthetic-original-password")
        credentials.save(secret, for: original.id)
        let store = NodeStore(storage: storage, credentials: credentials)
        var targets = [NodeConfiguration]()
        var changed = original; changed.host = "192.0.2.11"; targets.append(changed)
        changed = original; changed.sshPort = 2222; targets.append(changed)
        changed = original; changed.sshUser = "operator"; targets.append(changed)
        changed = original
        let otherWire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(8), count: 32))
        changed.sshHostKey = "ssh-ed25519 " + otherWire.base64EncodedString(); targets.append(changed)
        for target in targets {
            #expect(throws: NodeNookError.self) { try store.save(target, password: "") }
            #expect(store.servers == [original])
            #expect(storage.nodes == [original])
            #expect(credentials.load(for: original.id) == secret)
        }
    }
    @Test func sameTargetMetadataEditRetainsPassword() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original]), credentials = MemoryCredentialStore()
        let secret = try ServerCredential("synthetic-original-password")
        credentials.save(secret, for: original.id)
        let store = NodeStore(storage: storage, credentials: credentials)
        var changed = original; changed.name = "Renamed"
        try store.save(changed, password: "")
        #expect(store.servers == [changed])
        #expect(credentials.load(for: original.id) == secret)
    }
    @Test func localNameAndNotesEditSkipsCredentialsAndSurvivesBackup() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original])
        let credentials = ForbiddenCredentialAccess()
        let store = NodeStore(storage: storage, credentials: credentials, execute: { _, _, _, _, _ in
            Issue.record("Metadata editing must not issue SSH")
            return Data()
        })
        try store.saveServerMetadata(original.id, name: " Lab ", notes: " First line\nSecond line ")
        let edited = try #require(store.servers.first)
        #expect(edited.name == "Lab")
        #expect(edited.notes == "First line\nSecond line")
        #expect(try edited.target.identity == original.target.identity)
        #expect(edited.sshHostKey == original.sshHostKey)
        let reopened = NodeStore(storage: storage, credentials: credentials)
        #expect(reopened.servers == [edited])
        let backup = try LocalWorkspaceBackup.decodeArchive(from: LocalWorkspaceBackup.encodeArchive(nodes: reopened.servers))
        let restored = NodeStore(storage: FailingMetadataStorage([]), credentials: credentials)
        try restored.importMetadata(backup)
        #expect(restored.servers == [edited])

        storage.failSave = true
        #expect(throws: NodeNookError.self) { try store.saveServerMetadata(original.id, name: "", notes: "") }
        #expect(store.servers == [edited])
        storage.failSave = false
        try store.saveServerMetadata(original.id, name: "", notes: "")
        #expect(store.servers.first?.name == original.host)
        #expect(store.servers.first?.notes == nil)
        #expect(credentials.touches == 0)
    }

    @Test func switchingToKeyRemovesStalePasswordAndSwitchingBackRequiresOne() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original]), credentials = MemoryCredentialStore()
        credentials.save(try ServerCredential("synthetic-original-password"), for: original.id)
        let store = NodeStore(storage: storage, credentials: credentials)
        var key = original; key.identityFile = "/tmp/synthetic-unread-key"
        try store.save(key, password: nil)
        #expect(credentials.load(for: original.id) == nil)
        #expect(throws: NodeNookError.self) { try store.save(original, password: "") }
        #expect(store.servers == [key])
        try store.save(original, password: "synthetic-new-password")
        #expect(credentials.load(for: original.id) == (try ServerCredential("synthetic-new-password")))
    }
    @Test func failedMetadataSaveRestoresPasswordAndOriginalRecord() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original]), credentials = MemoryCredentialStore()
        let secret = try ServerCredential("synthetic-original-password")
        credentials.save(secret, for: original.id)
        let store = NodeStore(storage: storage, credentials: credentials)
        storage.failSave = true
        var changed = original; changed.host = "192.0.2.11"
        #expect(throws: NodeNookError.self) { try store.save(changed, password: "synthetic-new-password") }
        #expect(store.servers == [original])
        #expect(storage.nodes == [original])
        #expect(credentials.load(for: original.id) == secret)
    }
    @Test func localRemovalFailureRestoresCredentialThenSuccessfulRemovalPersists() throws {
        let original = try node()
        let storage = FailingMetadataStorage([original]), credentials = MemoryCredentialStore()
        let secret = try ServerCredential("synthetic-original-password")
        credentials.save(secret, for: original.id)
        let store = NodeStore(storage: storage, credentials: credentials)
        storage.failSave = true
        #expect(throws: NodeNookError.self) { try store.remove(original.id) }
        #expect(store.servers == [original])
        #expect(storage.nodes == [original])
        #expect(credentials.load(for: original.id) == secret)
        storage.failSave = false
        // Synchronous local operation; no refresh/maintain or network API is invoked.
        try store.remove(original.id)
        #expect(store.servers.isEmpty)
        #expect(storage.nodes.isEmpty)
        #expect(credentials.load(for: original.id) == nil)
    }
}
