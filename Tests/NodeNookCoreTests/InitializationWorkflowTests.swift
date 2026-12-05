import Foundation
import Testing
@testable import NodeNookCore

@MainActor private final class M2MemoryStorage: NodeConfigurationStorage {
    var nodes: [NodeConfiguration]
    init(_ nodes: [NodeConfiguration]) { self.nodes = nodes }
    func load() throws -> [NodeConfiguration]? { nodes }
    func save(_ configurations: [NodeConfiguration]) throws { nodes = configurations }
}
private actor M2ScriptedRemote {
    enum Response: Sendable { case data(Data), failure }
    struct Call: Sendable { let id: UUID; let writes: Bool; let timeout: TimeInterval }
    var responses: [Response]
    var calls: [Call] = []
    init(_ responses: [Response]) { self.responses = responses }
    func execute(_ node: NodeConfiguration, command: String, password: Data?, writes: Bool, timeout: TimeInterval) throws -> Data {
        calls.append(Call(id: node.id, writes: writes, timeout: timeout))
        guard !responses.isEmpty else { throw NodeNookError.transport }
        switch responses.removeFirst() {
        case .data(let data): return data
        case .failure: throw NodeNookError.transport
        }
    }
    func count() -> Int { calls.count }
    func writes() -> [Bool] { calls.map(\.writes) }
}

@Suite("One-click workflow and unknown-write recovery")
@MainActor struct InitializationWorkflowTests {
    private func server(_ host: String = "192.0.2.10") throws -> NodeConfiguration {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(7), count: 32))
        return try NodeConfiguration(name: "Synthetic server", host: host, sshHostKey: "ssh-ed25519 " + wire.base64EncodedString(), useAgent: true)
    }
    private func response(success: Bool = true, outcome: String = "read", os: String = "Synthetic Linux", steps: Bool = false) throws -> Data {
        let snapshot: [String: Any] = [
            "os": os, "cpu": "Synthetic CPU", "cpuCount": 2,
            "memoryTotalBytes": 2_147_483_648, "memoryAvailableBytes": 1_073_741_824,
            "diskTotalBytes": 20_000_000_000, "diskAvailableBytes": 10_000_000_000,
            "uptimeSeconds": 3600, "load": "0.1 0.1 0.1", "congestion": "bbr", "defaultQueue": "fq",
            "interfaceQueue": "fq", "swapBytes": 1_073_741_824, "timezone": "UTC", "ntpSynchronized": false,
            "fail2ban": "LoadState=loaded\nActiveState=active", "firewall": "unknown", "environment": "Synthetic tools",
            "bbrPersistence": "configured", "swapPersistence": "configured", "health": "healthy"]
        var envelope: [String: Any] = ["schema": 1, "success": success, "outcome": outcome, "snapshot": snapshot]
        if !success { envelope["error"] = "synthetic request outcome" }
        if steps { envelope["steps"] = [["title": "Synthetic initialization", "state": "confirmed", "detail": "Actual fixture readback"]] }
        return try JSONSerialization.data(withJSONObject: envelope)
    }
    private func store(_ nodes: [NodeConfiguration], remote: M2ScriptedRemote) -> NodeStore {
        NodeStore(storage: M2MemoryStorage(nodes), credentials: MemoryCredentialStore(), execute: { node, command, password, writes, timeout in
            try await remote.execute(node, command: command, password: password, writes: writes, timeout: timeout)
        })
    }
    private func grant(_ server: NodeConfiguration, action: MaintenanceAction = .initialize, options: MaintenanceOptions) throws -> MaintenanceAuthorization {
        try MaintenanceAuthorization(targetID: server.target.identity, hostKey: server.sshHostKey, action: action,
                                     expiresAt: Date().addingTimeInterval(120), options: options)
    }

    @Test func initializationRequiresPreflightAndExecutesOnceWithBoundOptions() async throws {
        let node = try server(), options = MaintenanceOptions(persistentBBR: true, swapMiB: 1024)
        let remote = try M2ScriptedRemote([.data(response()), .data(response(outcome: "confirmed", steps: true)), .data(response())])
        let model = store([node], remote: remote)
        let authorization = try grant(node, options: options)
        await model.maintain(node, action: .initialize, authorization: authorization, options: options)
        #expect(await remote.count() == 0)
        await model.refresh(node)
        #expect(model.hasFreshPreflight(node))
        await model.maintain(node, action: .initialize, authorization: authorization, options: options)
        #expect(await remote.writes() == [false, true])
        #expect(model.results[node.id]?.count == 1)
        #expect(!model.uncertainWrites.contains(node.id))
        #expect(!model.busy)
        await model.refresh(node)
        #expect(model.results[node.id]?.count == 1) // Reading must retain the last maintenance result.
        #expect(!model.hasFreshPreflight(node, now: Date().addingTimeInterval(301)))
    }

    @Test func mismatchedTargetAndOptionsNeverInvokeRemoteOrCreateUnknownOutcome() async throws {
        let node = try server(), other = try server("192.0.2.11")
        let options = MaintenanceOptions(persistentBBR: true)
        let remote = try M2ScriptedRemote([.data(response())]), model = store([node], remote: remote)
        await model.refresh(node)
        await model.maintain(node, action: .initialize, authorization: try grant(other, options: options), options: options)
        #expect(await remote.count() == 1)
        #expect(!model.uncertainWrites.contains(node.id))
        var changed = options; changed.swapMiB = 2048
        await model.maintain(node, action: .initialize, authorization: try grant(node, options: options), options: changed)
        #expect(await remote.count() == 1)
        #expect(!model.uncertainWrites.contains(node.id))
    }

    @Test func unknownWriteBlocksRetryUntilSuccessfulReadAndCannotBeClearedByRename() async throws {
        let node = try server(), options = MaintenanceOptions(persistentBBR: true)
        let remote = try M2ScriptedRemote([.data(response()), .failure, .failure, .data(response()), .data(response(outcome: "confirmed"))])
        let model = store([node], remote: remote)
        await model.refresh(node)
        await model.maintain(node, action: .initialize, authorization: try grant(node, options: options), options: options)
        #expect(model.uncertainWrites.contains(node.id))
        await model.maintain(node, action: .initialize, authorization: try grant(node, options: options), options: options)
        #expect(await remote.count() == 2)
        await model.refresh(node)
        #expect(model.uncertainWrites.contains(node.id))
        var renamed = node; renamed.name = "Renamed synthetic target"
        try model.save(renamed, password: nil)
        #expect(model.uncertainWrites.contains(node.id))
        await model.refresh(renamed)
        #expect(!model.uncertainWrites.contains(node.id))
        await model.maintain(renamed, action: .initialize, authorization: try grant(renamed, options: options), options: options)
        #expect(await remote.writes() == [false, true, false, false, true])
    }

    @Test func rejectedBeforeMutationDoesNotBecomeUnknownAndServerSnapshotsStayIndependent() async throws {
        let first = try server(), second = try server("192.0.2.11"), options = MaintenanceOptions()
        let remote = try M2ScriptedRemote([.data(response(os: "First Linux")), .data(response(os: "Second Linux")), .data(response(success: false, outcome: "rejected", os: "First Linux"))])
        let model = store([first, second], remote: remote)
        await model.refresh(first); await model.refresh(second)
        await model.maintain(first, action: .initialize, authorization: try grant(first, options: options), options: options)
        #expect(model.snapshots[first.id]?.os == "First Linux")
        #expect(model.snapshots[second.id]?.os == "Second Linux")
        #expect(!model.uncertainWrites.contains(first.id))
        #expect(model.status[first.id] == "操作未开始或已被拒绝")
    }

    @Test func invalidTimeoutIsRejectedBeforeAnySSHProcess() async throws {
        let node = try server()
        for timeout in [0.0, -1.0, 901.0, Double.infinity, Double.nan] {
            await #expect(throws: NodeNookError.self) {
                try await PublicSSH.execute(configuration: node, command: "true", timeoutSeconds: timeout)
            }
        }
    }
}
