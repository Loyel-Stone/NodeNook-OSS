import CryptoKit
import Foundation
import Testing
@testable import NodeNookCore

@Suite("Isolated loopback SSH", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["NODENOOK_LOOPBACK_FIXTURE"] != nil))
struct LoopbackTransportTests {
    @Test @MainActor func authenticationPinTerminalAndCancellation() async throws {
        let fixture = try Fixture()
        let server = try fixture.server()
        let pin = try await SSHHostKey.observe(address: server.host, port: server.sshPort)
        #expect(pin.publicKey == server.sshHostKey)

        let data = try await PublicSSH.execute(configuration: server, command: "printf LOOPBACK_KEY")
        #expect(String(decoding: data, as: UTF8.self) == "LOOPBACK_KEY")

        var changed = server
        changed.sshHostKey = try fixture.text("server/otherhost.pub")
        await #expect(throws: NodeNookError.ssh(.hostKey)) {
            _ = try await PublicSSH.execute(configuration: changed, command: "exit 0")
        }

        let rejected = try fixture.server(identity: "unauthorized")
        await #expect(throws: NodeNookError.ssh(.authentication)) {
            _ = try await PublicSSH.execute(configuration: rejected, command: "exit 0")
        }

        if ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] != nil {
            let encrypted = try fixture.server(identity: "encrypted")
            await #expect(throws: NodeNookError.ssh(.authentication)) {
                _ = try await PublicSSH.execute(configuration: encrypted, command: "exit 0")
            }
            let agent = try fixture.server(agent: true)
            let result = try await PublicSSH.execute(configuration: agent, command: "printf LOOPBACK_AGENT")
            #expect(String(decoding: result, as: UTF8.self) == "LOOPBACK_AGENT")
        }

        var received = Data()
        var exit: Int32?
        let start = ContinuousClock.now
        let terminal = try WorkspaceTerminalSession(configuration: server, password: nil,
            command: #"IFS= read -r value; printf '\033[32mreply:%s\033[0m\n' "$value"; awk 'BEGIN {for(i=0;i<3000;i++) printf "\033[32mANSI %04d\033[0m\n",i}'"#,
            columns: 96, rows: 24, receive: { received.append($0) }, ended: { exit = $0 })
        defer { terminal.disconnect() }
        terminal.send(Data("synthetic\n".utf8))
        let deadline = ContinuousClock.now + .seconds(12)
        while exit == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(exit == 0)
        let transcript = String(decoding: received, as: UTF8.self)
        #expect(transcript.contains("reply:synthetic"))
        #expect(transcript.contains("ANSI 2999"))
        print("LOOPBACK terminal_3000_ansi_total_ms \(milliseconds(start.duration(to: .now)))")

        let pending = Task { try await PublicSSH.execute(configuration: server, command: "sleep 10") }
        try await Task.sleep(for: .milliseconds(350))
        let cancellation = ContinuousClock.now
        pending.cancel()
        await #expect(throws: MaintenanceError.cancelled) { _ = try await pending.value }
        print("LOOPBACK cancellation_ms \(milliseconds(cancellation.duration(to: .now)))")
    }

    @Test func representativeTimings() async throws {
        let fixture = try Fixture()
        let server = try fixture.server()
        let delayed = try fixture.server(delayed: true)
        let scratch = fixture.root.appendingPathComponent("bench")
        let remote = fixture.root.appendingPathComponent("remote")
        let token = UUID().uuidString
        for attempt in 1...3 {
            let start = ContinuousClock.now
            let received = try await PublicSSH.execute(configuration: server, command: "printf LOOPBACK_OK")
            #expect(received == Data("LOOPBACK_OK".utf8))
            print("LOOPBACK command_ms \(attempt) \(milliseconds(start.duration(to: .now)))")
            for folder in ["small", "many"] {
                let start = ContinuousClock.now
                let result = try await WorkspaceSFTP.perform(.browse(remote.appendingPathComponent(folder).path),
                    on: server, password: nil, readBackIn: nil)
                #expect(result?.files.count == (folder == "small" ? 12 : 1200))
                print("LOOPBACK browse_\(folder)_ms \(attempt) \(milliseconds(start.duration(to: .now)))")
            }
            for size in [10, 100] {
                let paths = (source: scratch.appendingPathComponent("input-\(size)"),
                             download: scratch.appendingPathComponent("download-\(token)"),
                             remote: remote.appendingPathComponent("transfer-\(token)").path)
                for (route, config) in [("local", server), ("delay20", delayed)] where route == "local" || size == 10 {
                    let upload = ContinuousClock.now
                    _ = try await WorkspaceSFTP.perform(.upload(source: paths.source, destination: paths.remote, overwrite: false),
                        on: config, password: nil, readBackIn: nil)
                    print("LOOPBACK \(route)_upload_\(size)_ms \(attempt) \(milliseconds(upload.duration(to: .now)))")
                    let download = ContinuousClock.now
                    _ = try await WorkspaceSFTP.perform(.download(source: paths.remote, destination: paths.download, overwrite: false),
                        on: config, password: nil, readBackIn: nil)
                    print("LOOPBACK \(route)_download_\(size)_ms \(attempt) \(milliseconds(download.duration(to: .now)))")
                    #expect(try hash(paths.download) == hash(paths.source))
                    try FileManager.default.removeItem(at: paths.download)
                    _ = try await WorkspaceSFTP.perform(.remove(path: paths.remote, directory: false),
                        on: config, password: nil, readBackIn: nil)
                }
            }
        }
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }

    private func hash(_ path: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var digest = SHA256()
        while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty { digest.update(data: bytes) }
        return digest.finalize()
    }

    private struct Fixture {
        let root: URL
        init() throws {
            let path = try #require(ProcessInfo.processInfo.environment["NODENOOK_LOOPBACK_FIXTURE"])
            #expect(path.hasPrefix("/tmp/nodenook-loopback."))
            root = URL(fileURLWithPath: path, isDirectory: true)
        }
        func text(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func server(identity: String = "plain", agent: Bool = false, delayed: Bool = false) throws -> NodeConfiguration {
            try NodeConfiguration(name: "SSH loopback", host: "127.0.0.1",
                sshPort: #require(UInt16(text(delayed ? "delayed-port" : "port"))),
                sshUser: text("local-user"), sshHostKey: text("server/host.pub"),
                identityFile: agent ? nil : root.appendingPathComponent("client/" + identity).path, useAgent: agent)
        }
    }
}
