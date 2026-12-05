import Foundation
import Testing
@testable import NodeNookCore

@Suite("Server workspace")
struct WorkspaceTests {
    @Test func terminalAndSubsystemBorrowTheSameStrictSSHPlan() throws {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: 11, count: 32))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-fixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try SSHIdentityFiles.directory(root, create: true)
        let identity = root.appendingPathComponent("test-identity")
        try SSHIdentityFiles.writeNew(Data("synthetic placeholder, never executed".utf8), to: identity)
        let node = try NodeConfiguration(name: "Test", host: "192.0.2.10", sshPort: 2222,
                                         sshHostKey: "ssh-ed25519 " + wire.base64EncodedString(), identityFile: identity.path)

        let literal = "printf '%s\\n' 'argument'; uptime"
        let terminal = try PublicSSHLaunch(configuration: node, password: nil, mode: .terminal, command: literal)
        defer { terminal.close() }
        let sftp = try PublicSSHLaunch(configuration: node, password: nil, mode: .sftp)
        defer { sftp.close() }
        for launch in [terminal, sftp] {
            #expect(launch.arguments.contains("StrictHostKeyChecking=yes"))
            #expect(launch.arguments.contains("UpdateHostKeys=no"))
            #expect(launch.arguments.contains("ForwardAgent=no"))
            #expect(launch.arguments.contains("ForwardX11=no"))
            #expect(launch.arguments.contains("GlobalKnownHostsFile=/dev/null"))
            let known = try String(contentsOf: launch.directory.appendingPathComponent("known_hosts"), encoding: .utf8)
            #expect(known == "nodenook-public-target \(node.sshHostKey)\n")
        }
        #expect(terminal.arguments.contains("-tt"))
        #expect(terminal.arguments.contains("EscapeChar=none"))
        #expect(terminal.environment["TERM"] == "xterm-256color")
        #expect(Array(terminal.arguments.suffix(3)) == ["--", node.host, literal])
        #expect(sftp.arguments.contains("-T") && sftp.arguments.contains("-s"))
        #expect(Array(sftp.arguments.suffix(3)) == ["--", node.host, "sftp"])
    }

    @Test @MainActor func localPTYDeliversInputANSIAndWindowSize() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", #"test -t 0 && test -t 1 && IFS= read -r value && printf '\033[32mreply:%s\033[0m\n' "$value" && stty size"#]
        var received = Data()
        var exit: Int32?
        let session = try WorkspaceTerminalSession(process: child, launch: nil, columns: 60, rows: 18,
                                                    receive: { received.append($0) }, ended: { exit = $0 })
        defer { session.disconnect() }
        session.resize(columns: 90, rows: 28)
        session.send(Data("synthetic-input\n".utf8))
        let deadline = ContinuousClock.now + .seconds(3)
        while exit == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        let output = String(decoding: received, as: UTF8.self)
        #expect(exit == 0)
        #expect(output.contains("\u{1B}[32mreply:synthetic-input\u{1B}[0m"))
        #expect(output.contains("28 90"))
    }

    @Test func sftpNamesAndAttributesAreBinaryAndBounded() throws {
        let name = "中文 目录\n100% 'literal'"
        var point = SFTPFields(SFTPFields.string(name))
        #expect(try point.string() == name)
        #expect(point.empty)
        #expect(try WorkspaceRemotePath.child(name, in: "/tmp") == "/tmp/" + name)
        #expect(WorkspaceRemotePath.parent(of: "/tmp/a") == "/tmp")
        for invalid in ["", ".", "..", "two/paths", "null\u{0}byte"] {
            #expect(throws: WorkspaceFileError.self) { try WorkspaceRemotePath.child(invalid, in: "/tmp") }
        }
        var malformed = SFTPFields(SFTPFields.number(100) + Data([1, 2]))
        #expect(throws: NodeNookError.self) { try malformed.blob() }
        var attrs = SFTPFields(SFTPFields.number(5) + SFTPFields.offset(9_000_000_001) + SFTPFields.number(0o100640))
        let values = try attrs.attributes()
        #expect(values.bytes == 9_000_000_001 && values.permissions == 0o100640)
    }

    @Test func localSFTPSubsystemTransfersAndRenamesWithoutSilentOverwrite() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-protocol-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = work.appendingPathComponent("source")
        let download = work.appendingPathComponent("download")
        let folder = work.appendingPathComponent("remote").path
        let target = try WorkspaceRemotePath.child("零 1.txt", in: folder)
        let renamed = try WorkspaceRemotePath.child("renamed.txt", in: folder)
        let bytes = Data((0..<108_549).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: source)
        let listings = try WorkspaceSFTP.exerciseLocalSubsystem(in: work, actions: [
            .makeDirectory(folder), .upload(source: source, destination: target, overwrite: false),
            .rename(source: target, destination: renamed), .browse(folder),
            .download(source: renamed, destination: download, overwrite: false)
        ])
        #expect(listings.first?.files.map(\.name) == ["renamed.txt"])
        #expect(try Data(contentsOf: download) == bytes)
        #expect(throws: WorkspaceFileError.self) {
            _ = try WorkspaceSFTP.exerciseLocalSubsystem(in: work, actions: [
                .upload(source: source, destination: renamed, overwrite: false)
            ])
        }
        try Data([7, 9]).write(to: source)
        let final = try WorkspaceSFTP.exerciseLocalSubsystem(in: work, actions: [
            .upload(source: source, destination: renamed, overwrite: true),
            .download(source: renamed, destination: download, overwrite: true),
            .remove(path: renamed, directory: false), .browse(folder), .remove(path: folder, directory: true)
        ])
        #expect(try Data(contentsOf: download) == Data([7, 9]))
        #expect(final.first?.files.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test func mutationReadsItsDirectoryBackOnTheSameSubsystem() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-readback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let child = work.appendingPathComponent("created")
        let result = try WorkspaceSFTP.exerciseLocalSubsystem(in: work, actions: [.makeDirectory(child.path)], readBackIn: work.path)
        #expect(result.first?.files.map(\.name) == ["created"])
        let missing = work.appendingPathComponent("missing")
        let cleared = try WorkspaceSFTP.exerciseLocalSubsystem(in: work, actions: [.remove(path: child.path, directory: true)], readBackIn: missing.path)
        #expect(cleared.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: child.path))
    }

    @Test func statusOnly3XUIRequestAndProjectionExcludeSecrets() throws {
        let panel = WorkspaceBookmark(kind: .panel, name: "Fixture", value: "https://example.com/existing/base/")
        let request = try WorkspacePanelStatus.statusRequest(panel: panel, token: "synthetic-monitor-token")
        #expect(request.url?.absoluteString == "https://example.com/existing/base/panel/api/server/status")
        #expect(request.httpMethod == "GET" && !request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-monitor-token")
        for address in ["http://example.com/base/", "https://login:secret@example.com/", "https://example.com/?token=x"] {
            let invalid = WorkspaceBookmark(kind: .panel, name: "Invalid", value: address)
            #expect(throws: NodeNookError.self) { try WorkspacePanelStatus.statusRequest(panel: invalid, token: "synthetic-monitor-token") }
        }
        // Shape based on the v3 status shape, with synthetic values.
        let response = Data(#"""
        {"success":true,"obj":{"panelVersion":"3.10.2","panelGuid":"never-project-me","xray":{"state":"running",
        "version":"26.10.10","errorMsg":"private diagnostic text"},"netTraffic":{"sent":123,"recv":456},"clientSecrets":["ignored"]}}
        """#.utf8)
        let status = try WorkspacePanelStatus.decode(response)
        #expect(status.panelVersion == "3.10.2" && status.coreVersion == "26.10.10")
        #expect(status.serverBytesSent == 123 && status.serverBytesReceived == 456)
        #expect(status.coreState == "running" && status.coreReportedError)
        #expect(!String(reflecting: status).contains("never-project-me"))
        #expect(!String(reflecting: status).contains("private diagnostic text"))
        #expect(throws: NodeNookError.self) { try WorkspacePanelStatus.decode(Data(#"{"success":true,"obj":{}}"#.utf8)) }
    }


    @Test func panelHTTPResponsesDistinguishPermissionRateLimitAndRedirect() throws {
        let url = try #require(URL(string: "https://example.com/panel/api/server/status"))
        func response(_ status: Int, _ mime: String = "application/json") throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime]))
        }
        try WorkspacePanelStatus.validateStatusResponse(response(200))
        #expect(throws: NodeNookError.redirectBlocked) {
            try WorkspacePanelStatus.validateStatusResponse(response(302))
        }
        #expect(throws: NodeNookError.invalidResponse) {
            try WorkspacePanelStatus.validateStatusResponse(response(200, "text/html"))
        }
        for code in [401, 403, 404, 405, 429] {
            #expect(throws: NodeNookError.self) {
                try WorkspacePanelStatus.validateStatusResponse(response(code))
            }
        }
    }

    @Test func familiarApplicationsRequireObservedUnitsAndExplicitBaoTaEvidence() throws {
        let json = Data(#"""
        {"loadedInventoryAvailable":true,"installedInventoryAvailable":true,"truncated":false,"units":[
        {"unit":"docker.service","active":"active"},{"unit":"httpd.service","active":"inactive"},
        {"unit":"snap.certbot.renew.service"},{"unit":"1panel-core.service"},{"unit":"bt.service"},
        {"unit":"redis-server.service"},{"unit":"portainer.service"}]}
        """#.utf8)
        let units = try WorkspaceApplicationCatalog.decode(json).units
        #expect(units.compactMap(\.productName) == ["Docker Engine", "Apache HTTP Server", "Certbot", "1Panel Core", "Redis", "Portainer"])
        #expect(units[1].active == "inactive")
        #expect(units[2].active == nil)
        #expect(!units.contains { $0.productName == "Nginx" })
        let verified = try WorkspaceApplicationCatalog.decode(Data(String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: #""unit":"bt.service""#, with: #""unit":"bt.service","baotaEvidence":true"#).utf8))
        #expect(verified.units.first { $0.unit == "bt.service" }?.productName == "BaoTa Panel")
    }

    @Test @MainActor func cancelledCredentialWaitDoesNotStartWorkspaceSSH() async throws {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: 11, count: 32))
        let node = try NodeConfiguration(name: "Test", host: "192.0.2.10", sshHostKey: "ssh-ed25519 " + wire.base64EncodedString())
        let credentials = PendingSSHCredential()
        let store = NodeStore(storage: WorkspaceNodeFixture(nodes: [node]), credentials: credentials) { _, _, _, _, _ in
            Issue.record("SSH must not start after a cancelled credential wait")
            throw NodeNookError.transport
        }
        let task = Task { try await store.readWorkspaceApplications(node) }
        let deadline = ContinuousClock.now + .seconds(2)
        while credentials.waiting == nil, ContinuousClock.now < deadline { await Task.yield() }
        try #require(credentials.waiting != nil)
        task.cancel()
        credentials.waiting?.resume(returning: try ServerCredential("synthetic-display-only"))
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func inventoryRequiresActualUnitsAndDoesNotInferMissingState() throws {
        let data = Data(#"""
        {"units":[{"unit":"nginx.service","installation":"enabled","active":"active"},
        {"unit":"example.service","installation":"disabled"}],
        "loadedInventoryAvailable":true,"installedInventoryAvailable":true,"truncated":false}
        """#.utf8)
        let inventory = try WorkspaceApplicationCatalog.decode(data)
        #expect(inventory.units.count == 2 && inventory.units[1].active == nil)
        for unit in ["bad name.service", "-a.service", "ssh@.service", "warp-svc.socket"] {
            #expect(!WorkspaceApplication.isUnit(unit))
        }
        let details = WorkspaceServiceDetails(status: "LoadState=loaded\nMainPID=42\nMemoryCurrent=[not set]\nPackageVersion=1.24.0\n")
        #expect(details.processID == 42 && details.memoryBytes == nil && details.version == "1.24.0")
        #expect(details.listeners(in: nil).isEmpty)
    }
}

@MainActor private final class PendingSSHCredential: CredentialStore {
    var waiting: CheckedContinuation<ServerCredential?, Never>?
    func save(_ credential: ServerCredential, for account: UUID) throws {}
    func load(for account: UUID) throws -> ServerCredential? {
        Issue.record("Expected the asynchronous SSH credential path")
        return nil
    }
    func loadForSSH(for account: UUID) async throws -> ServerCredential? {
        await withCheckedContinuation { waiting = $0 }
    }
    func delete(for account: UUID) throws {}
}

@MainActor private struct WorkspaceNodeFixture: NodeConfigurationStorage {
    let nodes: [NodeConfiguration]
    func load() -> [NodeConfiguration]? { nodes }
    func save(_ configurations: [NodeConfiguration]) throws {}
}
