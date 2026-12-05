import Foundation
import Security
import Testing
@testable import NodeNookCore

/// Synthetic configuration, storage and backup tests.
@Suite("Public foundation isolation and persistence")
@MainActor struct PublicFoundationTests {
    private func pin(byte: UInt8 = 7) throws -> String {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: byte, count: 32))
        return try SSHHostKey("ssh-ed25519 " + wire.base64EncodedString()).publicKey
    }
    private func server(name: String = "Synthetic server", host: String = "192.0.2.10") throws -> NodeConfiguration {
        try NodeConfiguration(name: name, host: host, sshHostKey: pin(), useAgent: true)
    }
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nodenook-public-foundation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return root
    }

    @Test(arguments: ["-oProxyCommand=bad", "a;b", "user name", "root\nother"])
    func rejectsInjectedSSHUsers(_ user: String) throws {
        let key = try pin()
        #expect(throws: NodeNookError.self) {
            try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshUser: user, sshHostKey: key)
        }
    }
    @Test func rejectsAmbiguousAddressAndInvalidPin() throws {
        let key = try pin()
        #expect(throws: NodeNookError.self) { try NodeConfiguration(name: "Synthetic", host: "192.0.2.10;id", sshHostKey: key) }
        #expect(throws: NodeNookError.self) { try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshHostKey: "SHA256:not-a-public-key") }
        #expect(throws: NodeNookError.self) { try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshHostKey: key, identityFile: "/tmp/key", useAgent: true) }
        let target = try server().target
        #expect(target.hostKey.publicKey == key)
        #expect(target.identity != (try server(host: "192.0.2.11").target.identity))
    }
    @Test func persistenceEditRemoveReloadWithoutCredentials() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = JSONNodeConfigurationStorage(directory: root)
        #expect(try store.load() == nil)
        let first = try server(), second = try server(name: "Second", host: "192.0.2.11")
        let credentials = MemoryCredentialStore()
        let secret = try ServerCredential("synthetic-secret-not-for-json")
        credentials.save(secret, for: first.id)
        try store.save([first, second])
        #expect(try store.load() == [first, second])
        var edited = first; edited.name = "Edited"; edited.sshPort = 2222
        try store.save([edited, second])
        #expect(try JSONNodeConfigurationStorage(directory: root).load() == [edited, second])
        try store.save([second])
        #expect(try store.load() == [second])
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(!text.contains("synthetic-secret-not-for-json"))
        #expect(!text.contains("password"))
        #expect(credentials.load(for: first.id) == secret)
        credentials.delete(for: first.id)
        #expect(credentials.load(for: first.id) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
    @Test func persistenceRejectsSymlinkAndInvalidLoadedConfiguration() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("original.json")
        let storage = JSONNodeConfigurationStorage(directory: root.appendingPathComponent("store"))
        let original = Data("untouched".utf8)
        try original.write(to: outside)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: storage.file, withDestinationURL: outside)
        #expect(throws: NodeNookError.self) { _ = try storage.load() }
        #expect(throws: NodeNookError.self) { try storage.save([server()]) }
        #expect(try Data(contentsOf: outside) == original)
        try FileManager.default.removeItem(at: storage.file)
        var invalid = try server(); invalid.sshUser = "root;id"
        let nodeJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(invalid))
        try JSONSerialization.data(withJSONObject: ["version": 1, "nodes": [nodeJSON]]).write(to: storage.file)
        #expect(throws: NodeNookError.self) { _ = try storage.load() }
    }
    @Test func namespacesArePublicWithoutTouchingKeychainOrPrivateData() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let privateDirectory = root.appendingPathComponent("Library/Application Support/NodeNook")
        try FileManager.default.createDirectory(at: privateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = privateDirectory.appendingPathComponent("private-sentinel")
        try Data("untouched-private-fixture".utf8).write(to: marker)
        let opened = try ReleaseDataDirectory.open(in: root)
        #expect(opened.url.lastPathComponent == "NodeNookPublic")
        #expect(opened.url != privateDirectory)
        #expect(try Data(contentsOf: marker) == Data("untouched-private-fixture".utf8))
        let query = KeychainCredentialStore().query(for: UUID())
        #expect(query[kSecAttrService as String] as? String == "org.nodenook.public.ssh-password")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecAttrAccessGroup as String] == nil)
    }
    @Test func backupRoundTripRejectsPrivateMarkerAndSymlink() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let node = try server()
        let bytes = try LocalWorkspaceBackup.encodeArchive(nodes: [node])
        let file = root.appendingPathComponent("servers.json")
        try LocalWorkspaceBackup.write(data: bytes, to: file)
        #expect(try LocalWorkspaceBackup.read(from: file).nodes == [node])
        let foreign = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: WorkspaceBackupArchive.expectedMarker, with: "NodeNook-Workspace-Metadata-v1")
        #expect(throws: NodeNookError.self) { _ = try LocalWorkspaceBackup.decodeArchive(from: Data(foreign.utf8)) }
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: NodeNookError.self) { _ = try LocalWorkspaceBackup.read(from: link) }
        #expect(throws: NodeNookError.self) { try LocalWorkspaceBackup.write(data: bytes, to: link) }
    }
}
