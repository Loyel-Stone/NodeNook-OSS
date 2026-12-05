import Foundation
import Testing
@testable import NodeNookCore

@MainActor private final class M3MetadataStorage: NodeConfigurationStorage {
    var nodes: [NodeConfiguration]
    init(_ nodes: [NodeConfiguration]) { self.nodes = nodes }
    func load() throws -> [NodeConfiguration]? { nodes }
    func save(_ nodes: [NodeConfiguration]) throws { self.nodes = nodes }
}
private actor M3RemoteReplies {
    enum Reply: Sendable { case data(Data), failure }
    struct Call: Sendable { let nodeID: UUID; let writes: Bool; let timeout: TimeInterval }
    var replies: [Reply]
    var calls: [Call] = []
    init(_ replies: [Reply]) { self.replies = replies }
    func execute(_ node: NodeConfiguration, command: String, password: Data?, writes: Bool, timeout: TimeInterval) throws -> Data {
        calls.append(Call(nodeID: node.id, writes: writes, timeout: timeout))
        guard !replies.isEmpty else { throw NodeNookError.transport }
        switch replies.removeFirst() {
        case .data(let data): return data
        case .failure: throw NodeNookError.transport
        }
    }
    func readOnlyCalls() -> Bool { calls.allSatisfy { !$0.writes && $0.timeout == 90 } }
    func count() -> Int { calls.count }
}

@Suite("Server metadata and network integration")
@MainActor struct ServerIntegrationTests {
    private func node(_ host: String = "192.0.2.10", notes: String? = nil) throws -> NodeConfiguration {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(7), count: 32))
        return try NodeConfiguration(name: "Synthetic node", host: host,
            sshHostKey: "ssh-ed25519 " + wire.base64EncodedString(), useAgent: true, notes: notes)
    }
    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nodenook-network-integration-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return root
    }
    private func data(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private func inventory(_ label: String) throws -> Data {
        try data(["schema": 1, "success": true, "inventory": [
            "capturedAt": label, "interfaces": [["name": label, "state": "UP", "addresses": ["192.0.2.10/24"]]],
            "routes": [], "listeners": [],
            "warp": ["installation": "unknown", "serviceState": "unknown", "clientState": "unknown", "trafficEvidence": "unknown"],
            "access": ["currentUser": "synthetic", "uid": 1000, "groups": ["synthetic"], "authorizedKeysState": "unknown", "keyFingerprints": []],
            "warnings": ["synthetic only"]]])
    }
    private func diagnostic(_ url: String) throws -> Data {
        let stage: [String: Any] = ["state": "passed", "detail": "synthetic phase", "milliseconds": 1.0]
        return try data(["schema": 1, "success": true, "diagnostic": [
            "targetURL": url, "measuredFrom": "server", "resolvedAddresses": ["192.0.2.20"],
            "connectedAddress": "192.0.2.20", "dns": stage, "tcp": stage, "tls": stage, "http": stage,
            "httpStatus": 200, "totalMilliseconds": 4.0]])
    }
    private func maintenance(success: Bool = true, outcome: String = "read") throws -> Data {
        try data(["schema": 1, "success": success, "outcome": outcome, "snapshot": [
            "os": "Synthetic preflight OS", "cpu": "Synthetic CPU", "cpuCount": 2,
            "memoryTotalBytes": 2048, "memoryAvailableBytes": 1024,
            "diskTotalBytes": 8000, "diskAvailableBytes": 4000, "uptimeSeconds": 60,
            "load": "0 0 0", "congestion": "cubic", "defaultQueue": "fq_codel", "interfaceQueue": "fq_codel",
            "swapBytes": 0, "timezone": "UTC", "ntpSynchronized": false,
            "fail2ban": "unknown", "firewall": "unknown", "environment": "synthetic preflight"]])
    }
    private func model(_ nodes: [NodeConfiguration], remote: M3RemoteReplies) -> NodeStore {
        NodeStore(storage: M3MetadataStorage(nodes), credentials: MemoryCredentialStore(), execute: { node, command, password, writes, timeout in
            try await remote.execute(node, command: command, password: password, writes: writes, timeout: timeout)
        })
    }

    @Test func applicationRefreshReusesOnlyItsOwnRecentNetworkInventory() async throws {
        let first = try node()
        let second = try node("192.0.2.11")
        let catalog = try data(["units": [], "loadedInventoryAvailable": true, "installedInventoryAvailable": true, "truncated": false])
        let remote = try M3RemoteReplies([
            .data(inventory("first")), .data(catalog),
            .data(catalog), .data(inventory("second")), .data(catalog),
            .data(inventory("explicit")),
        ])
        let store = model([first, second], remote: remote)
        await store.inspectNetwork(first)
        _ = try await store.readWorkspaceApplications(first)
        #expect(await remote.count() == 2)
        _ = try await store.readWorkspaceApplications(second)
        #expect(await remote.count() == 4)
        _ = try await store.readWorkspaceApplications(second)
        #expect(await remote.count() == 5)
        await store.inspectNetwork(second)
        #expect(await remote.count() == 6)
        #expect(store.networkInventories[first.id]?.capturedAt == "first")
        #expect(store.networkInventories[second.id]?.capturedAt == "explicit")
    }

    @Test func missingNotesInOldJSONLoadsWithoutMigrationAndNewNotesPersistInBackup() throws {
        let root = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let original = try node()
        #expect(original.sshEndpoint == "root@192.0.2.10:22")
        let ipv6 = try node("2001:db8::10")
        #expect(ipv6.sshEndpoint == "root@[2001:db8::10]:22")
        let encoded = try JSONEncoder().encode(original)
        let object = try JSONSerialization.jsonObject(with: encoded)
        var row = try #require(object as? [String: Any])
        row.removeValue(forKey: "notes")
        let oldJSON = try data(["version": 1, "nodes": [row]])
        let storage = JSONNodeConfigurationStorage(directory: root)
        try oldJSON.write(to: storage.file)
        let optionalLoaded = try storage.load()
        let loaded = try #require(optionalLoaded)
        #expect(loaded.count == 1 && loaded[0].notes == nil)
        #expect(try Data(contentsOf: storage.file) == oldJSON) // Reading never rewrites the existing schema.
        var updated = loaded[0]; updated.notes = "Lab node · IPv6 maintenance\nSynthetic note"
        try storage.save([updated])
        #expect(try storage.load()?.first?.notes == updated.notes)
        let backup = try LocalWorkspaceBackup.encodeArchive(nodes: [updated])
        #expect(try LocalWorkspaceBackup.decodeArchive(from: backup).nodes == [updated])
    }

    @Test func notesBoundsRejectBeforePersistenceOrImport() throws {
        #expect(throws: NodeNookError.self) { try node(notes: String(repeating: "n", count: 2001)) }
        #expect(throws: NodeNookError.self) { try node(notes: "synthetic\0note") }
        var invalid = try node(); invalid.notes = String(repeating: "n", count: 2001)
        #expect(throws: NodeNookError.self) { try LocalWorkspaceBackup.encodeArchive(nodes: [invalid]) }
        let root = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = JSONNodeConfigurationStorage(directory: root)
        #expect(throws: NodeNookError.self) { try storage.save([invalid]) }
        #expect(!FileManager.default.fileExists(atPath: storage.file.path))
    }

    @Test func networkEvidenceIsPerNodeAndEditingTargetInvalidatesOnlyThatNode() async throws {
        let first = try node(), second = try node("192.0.2.11")
        let firstURL = "https://first.example/", secondURL = "https://second.example/"
        let remote = try M3RemoteReplies([.data(inventory("first-eth")), .data(inventory("second-eth")),
            .data(diagnostic(firstURL)), .data(diagnostic(secondURL))])
        let store = model([first, second], remote: remote)
        await store.inspectNetwork(first); await store.inspectNetwork(second)
        await store.diagnoseService(first, target: try NetworkDiagnosticTarget(url: firstURL, authorized: true))
        await store.diagnoseService(second, target: try NetworkDiagnosticTarget(url: secondURL, authorized: true))
        #expect(store.networkInventories[first.id]?.interfaces.first?.name == "first-eth")
        #expect(store.networkInventories[second.id]?.interfaces.first?.name == "second-eth")
        #expect(store.serviceDiagnostics[first.id]?.targetURL == firstURL)
        #expect(store.serviceDiagnostics[second.id]?.targetURL == secondURL)
        #expect(store.snapshots.isEmpty && !store.hasFreshPreflight(first))
        #expect(await remote.readOnlyCalls())
        var edited = first; edited.host = "192.0.2.12"
        try store.save(edited, password: nil)
        #expect(store.networkInventories[first.id] == nil && store.serviceDiagnostics[first.id] == nil)
        #expect(store.networkInventories[second.id] != nil && store.serviceDiagnostics[second.id] != nil)
    }

    @Test func mismatchedDiagnosticAndReadErrorsRetainPreviouslyBoundEvidence() async throws {
        let server = try node(), target = try NetworkDiagnosticTarget(url: "https://service.example/", authorized: true)
        let remote = try M3RemoteReplies([.data(diagnostic("https://different.example/")),
            .data(diagnostic(target.url)), .data(diagnostic("https://different.example/")),
            .data(inventory("preserved-eth")), .failure])
        let store = model([server], remote: remote)
        await store.diagnoseService(server, target: target)
        #expect(store.serviceDiagnostics[server.id] == nil)
        await store.diagnoseService(server, target: target)
        #expect(store.serviceDiagnostics[server.id]?.targetURL == target.url)
        await store.diagnoseService(server, target: target)
        #expect(store.serviceDiagnostics[server.id]?.targetURL == target.url)
        #expect(store.notice != nil)
        await store.inspectNetwork(server); await store.inspectNetwork(server)
        #expect(store.networkInventories[server.id]?.capturedAt == "preserved-eth")
        #expect(store.networkStatus[server.id]?.contains("未完成") == true)
        #expect(await remote.count() == 5)
    }

    @Test func networkReadsNeverClearUnknownMaintenanceOrReplaceSystemPreflight() async throws {
        let server = try node(), options = MaintenanceOptions(persistentBBR: true)
        let remote = try M3RemoteReplies([.data(maintenance()), .data(maintenance(success: false, outcome: "unknown")),
            .data(inventory("network-only")), .data(diagnostic("https://service.example/"))])
        let store = model([server], remote: remote)
        await store.refresh(server)
        let grant = try MaintenanceAuthorization(targetID: server.target.identity, hostKey: server.sshHostKey,
            action: .initialize, expiresAt: Date().addingTimeInterval(120), options: options)
        await store.maintain(server, action: .initialize, authorization: grant, options: options)
        #expect(store.uncertainWrites.contains(server.id))
        let checkedAt = store.updatedAt[server.id]
        await store.inspectNetwork(server)
        await store.diagnoseService(server, target: try NetworkDiagnosticTarget(url: "https://service.example/", authorized: true))
        #expect(store.uncertainWrites.contains(server.id))
        #expect(!store.hasFreshPreflight(server))
        #expect(store.updatedAt[server.id] == checkedAt)
        #expect(store.snapshots[server.id]?.os == "Synthetic preflight OS")
    }
}
