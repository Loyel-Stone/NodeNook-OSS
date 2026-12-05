import Foundation
import Testing
@testable import NodeNookCore

/// Host key and tunnel launch-plan regression cases.
/// These tests only build argument arrays or use synthetic temporary pin files.
@Suite("Public SSH host pins and isolated launch plans")
@MainActor struct PublicSSHPlanTests {
    private func pin(_ byte: UInt8 = 7) throws -> SSHHostKey {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: byte, count: 32))
        return try SSHHostKey("ssh-ed25519 " + wire.base64EncodedString())
    }
    private func node() throws -> NodeConfiguration {
        try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshHostKey: pin().publicKey, useAgent: true)
    }
    @Test func managementTunnelUsesStrictPinsAndOnlyLoopbackForwarding() throws {
        let server = try node()
        let known = URL(fileURLWithPath: "/tmp/nodenook-synthetic/known_hosts")
        let plan = try SSHLaunchPlan(configuration: server, localPort: 18080, remotePort: 8080,
            knownHosts: known, agentSocket: "/tmp/nodenook-synthetic/agent")
        let args = plan.arguments
        for option in ["StrictHostKeyChecking=yes", "GlobalKnownHostsFile=/dev/null", "UpdateHostKeys=no",
                       "VerifyHostKeyDNS=no", "HostKeyAlgorithms=ssh-ed25519", "ForwardAgent=no", "ForwardX11=no",
                       "PasswordAuthentication=no", "AddKeysToAgent=no", "ExitOnForwardFailure=yes",
                       "ProxyCommand=none", "ProxyJump=none"] { #expect(args.contains(option)) }
        #expect(args.contains(SSHFilePath.option("UserKnownHostsFile", known.path)))
        #expect(args.contains("HostKeyAlias=nodenook-" + server.id.uuidString.lowercased()))
        #expect(args.contains("127.0.0.1:18080:127.0.0.1:8080"))
        #expect(Array(args.prefix(2)) == ["-F", "/dev/null"])
        #expect(Array(args.suffix(2)) == ["--", "192.0.2.10"])
    }
    @Test func jumpHostPinsAreIsolatedAndInputCannotInjectOptions() throws {
        let key = try pin().publicKey
        let method = SSHConnectionMethod.jumpHost(user: "operator", host: "192.0.2.20", port: 2222, hostKey: key)
        #expect(method.knownHostsEntries() == "[192.0.2.20]:2222 \(key)\n")
        #expect(throws: TunnelFailure.hostKey) { _ = try method.openSSHArguments() }
        let args = try method.openSSHArguments(knownHosts: URL(fileURLWithPath: "/tmp/synthetic-known"), identityFile: nil, agentSocket: nil)
        #expect(args.joined(separator: " ").contains("StrictHostKeyChecking=yes"))
        #expect(args.joined(separator: " ").contains("GlobalKnownHostsFile=/dev/null"))
        for host in ["bad;id", "-oProxyCommand=bad", "host name", "host\nname"] {
            #expect(throws: NodeNookError.self) { _ = try SSHConnectionMethod.socks5(host: host, port: 1080).validated() }
            #expect(throws: NodeNookError.self) { _ = try SSHConnectionMethod.jumpHost(user: nil, host: host, port: 22).validated() }
        }
    }
    @Test func pinObservationIsNotApprovalAndChangedPinIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nodenook-public-pin-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pins = InitialSSHHostPins(directory: root), key = try pin()
        #expect(throws: MaintenanceError.identityNotConfirmed) {
            try pins.confirm(address: "192.0.2.10", port: 22, key: key, consoleFingerprint: "SHA256:wrong")
        }
        #expect(try pins.read(address: "192.0.2.10", port: 22) == nil)
        try pins.confirm(address: "192.0.2.10", port: 22, key: key, consoleFingerprint: key.fingerprint)
        #expect(try pins.read(address: "192.0.2.10", port: 22) == key)
        let changed = try pin(8)
        #expect(throws: MaintenanceError.hostKey) { try pins.save(address: "192.0.2.10", port: 22, key: changed) }
        let scanned = Data(("192.0.2.10 " + key.publicKey + "\n").utf8)
        #expect(try SSHHostKey.scannedKey(scanned, address: "192.0.2.10", port: 22) == key)
        #expect(throws: MaintenanceError.hostKey) { _ = try SSHHostKey.scannedKey(scanned, address: "192.0.2.11", port: 22) }
    }
    @Test func helperOutsideReviewedPublicBundleIsRejectedBeforeSecrets() throws {
        #expect(throws: SSHIdentityError.untrustedHelper) {
            _ = try TrustedAskpassHelper.production(URL(fileURLWithPath: "/tmp/synthetic-untrusted-helper"))
        }
        let secret = try MaintenanceSecret("synthetic-unused-password")
        defer { secret.clear() }
        let plan = try SSHLaunchPlan(configuration: node(), localPort: 18080, remotePort: 8080,
            knownHosts: URL(fileURLWithPath: "/tmp/synthetic-known"), sessionPassword: secret,
            askpassHelper: URL(fileURLWithPath: "/tmp/synthetic-untrusted-helper"))
        let process = SystemTunnelProcess()
        #expect(throws: SSHIdentityError.untrustedHelper) {
            try process.launch(plan) { _, _ in }
        }
        #expect(!process.isRunning)
    }
}
