import Foundation
import Testing
@testable import NodeNookCore

@Suite("Public encrypted workspace backup")
struct WorkspaceEncryptionTests {
    let password = "synthetic-backup-passphrase-27"
    private func metadata() throws -> Data {
        let wire = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(3), count: 32))
        let node = try NodeConfiguration(name: "Synthetic", host: "192.0.2.10", sshHostKey: "ssh-ed25519 " + wire.base64EncodedString(), useAgent: true)
        return try LocalWorkspaceBackup.encodeArchive(nodes: [node])
    }
    @Test func roundTripUsesFreshSaltAndHidesMetadata() throws {
        let original = try metadata()
        let encrypted = try LocalWorkspaceEncryption.encrypt(original, passphrase: password)
        let again = try LocalWorkspaceEncryption.encrypt(original, passphrase: password)
        #expect(encrypted != again)
        #expect(!String(decoding: encrypted, as: UTF8.self).contains("192.0.2.10"))
        #expect(!String(decoding: encrypted, as: UTF8.self).contains(password))
        #expect(try LocalWorkspaceEncryption.decrypt(encrypted, passphrase: password) == original)
    }
    @Test func wrongPasswordAndCiphertextTamperReject() throws {
        let encrypted = try LocalWorkspaceEncryption.encrypt(metadata(), passphrase: password)
        #expect(throws: WorkspaceEncryptionError.authenticationFailed) {
            _ = try LocalWorkspaceEncryption.decrypt(encrypted, passphrase: "another-synthetic-password")
        }
        var json = try #require(JSONSerialization.jsonObject(with: encrypted) as? [String: Any])
        let encodedCiphertext = try #require(json["combinedCiphertextBase64"] as? String)
        var ciphertext = try #require(Data(base64Encoded: encodedCiphertext))
        ciphertext[ciphertext.count - 1] ^= 1
        json["combinedCiphertextBase64"] = ciphertext.base64EncodedString()
        let tampered = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: WorkspaceEncryptionError.authenticationFailed) {
            _ = try LocalWorkspaceEncryption.decrypt(tampered, passphrase: password)
        }
    }
    @Test func validatesHeaderMarkerAndResourceBoundsBeforeKDF() throws {
        let encrypted = try LocalWorkspaceEncryption.encrypt(metadata(), passphrase: password)
        let original = try #require(JSONSerialization.jsonObject(with: encrypted) as? [String: Any])
        for (field, value) in [("marker", "private-archive" as Any), ("iterations", 0 as Any),
                               ("iterations", 1_000_001 as Any), ("plaintextByteCount", -1 as Any),
                               ("saltBase64", "AA==" as Any)] {
            var changed = original
            var header = try #require(changed["header"] as? [String: Any])
            header[field] = value; changed["header"] = header
            let bytes = try JSONSerialization.data(withJSONObject: changed)
            #expect(throws: WorkspaceEncryptionError.invalidEnvelope) {
                _ = try LocalWorkspaceEncryption.decrypt(bytes, passphrase: password)
            }
        }
        #expect(throws: WorkspaceEncryptionError.fileTooLarge) {
            _ = try LocalWorkspaceEncryption.decrypt(Data(repeating: 0, count: LocalWorkspaceEncryption.maximumEnvelopeBytes + 1), passphrase: password)
        }
        #expect(throws: WorkspaceEncryptionError.weakPassphrase) {
            _ = try LocalWorkspaceEncryption.encrypt(metadata(), passphrase: "short")
        }
    }
}
