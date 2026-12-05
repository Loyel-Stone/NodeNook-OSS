import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum WorkspaceEncryptionError: Error, Equatable, LocalizedError, Sendable {
    case weakPassphrase, invalidEnvelope, authenticationFailed, fileTooLarge, cryptoFailure
    public var errorDescription: String? {
        switch self {
        case .weakPassphrase: L10n.text("备份口令至少需要 12 个字符，最多 256 字节，不能包含空字符。")
        case .invalidEnvelope: L10n.text("加密备份格式或加密参数无效。请选择公开版工作区备份。")
        case .authenticationFailed: L10n.text("口令错误，或备份文件已被修改，未导入任何数据。")
        case .fileTooLarge: L10n.text("备份文件超过安全上限。")
        case .cryptoFailure: L10n.text("无法生成随机数或派生加密密钥，未保存备份。")
        }
    }
}

/// Reuses v1's PBKDF2-HMAC-SHA256 / AES-256-GCM engine for public workspace
/// metadata. The independent marker intentionally prevents private backup import.
public enum LocalWorkspaceEncryption {
    public static let marker = "NodeNookPublic-Encrypted-Workspace-v2"
    public static let maximumEnvelopeBytes = 4 * ((WorkspaceBackupArchive.maximumArchiveBytes + 28 + 2) / 3) + 8192
    private static let iterations: UInt32 = 200_000
    private struct Header: Codable {
        let marker: String
        let schema: Int
        let kdf: String
        let iterations: UInt32
        let saltBase64: String
        let cipher: String
        let plaintextByteCount: Int
        let plaintextSHA256: String
    }
    private struct Envelope: Codable {
        let header: Header
        let combinedCiphertextBase64: String
    }
    public static func encrypt(_ data: Data, passphrase: String) throws -> Data {
        try validatePassphrase(passphrase)
        guard data.count <= WorkspaceBackupArchive.maximumArchiveBytes else { throw WorkspaceEncryptionError.fileTooLarge }
        _ = try LocalWorkspaceBackup.decodeArchive(from: data)
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw WorkspaceEncryptionError.cryptoFailure }
        let header = Header(marker: marker, schema: 1, kdf: "PBKDF2-HMAC-SHA256", iterations: iterations,
                            saltBase64: salt.base64EncodedString(), cipher: "AES-256-GCM",
                            plaintextByteCount: data.count, plaintextSHA256: digest(data))
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: canonical(header))
        guard let combined = sealed.combined else { throw WorkspaceEncryptionError.cryptoFailure }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Envelope(header: header, combinedCiphertextBase64: combined.base64EncodedString()))
    }
    public static func decrypt(_ data: Data, passphrase: String) throws -> Data {
        try validatePassphrase(passphrase)
        guard data.count <= maximumEnvelopeBytes else { throw WorkspaceEncryptionError.fileTooLarge }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw WorkspaceEncryptionError.invalidEnvelope }
        let header = envelope.header
        guard header.marker == marker, header.schema == 1, header.kdf == "PBKDF2-HMAC-SHA256", header.cipher == "AES-256-GCM",
              (10_000...1_000_000).contains(header.iterations),
              (1...WorkspaceBackupArchive.maximumArchiveBytes).contains(header.plaintextByteCount),
              header.plaintextSHA256.count == 64, header.plaintextSHA256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              let salt = Data(base64Encoded: header.saltBase64), salt.count == 16,
              let combined = Data(base64Encoded: envelope.combinedCiphertextBase64), combined.count == header.plaintextByteCount + 28 else {
            throw WorkspaceEncryptionError.invalidEnvelope
        }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: header.iterations)
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            plaintext = try AES.GCM.open(box, using: key, authenticating: canonical(header))
        } catch { throw WorkspaceEncryptionError.authenticationFailed }
        guard plaintext.count == header.plaintextByteCount, digest(plaintext) == header.plaintextSHA256 else {
            throw WorkspaceEncryptionError.authenticationFailed
        }
        _ = try LocalWorkspaceBackup.decodeArchive(from: plaintext)
        return plaintext
    }
    private static func validatePassphrase(_ value: String) throws {
        guard value.count >= 12, value.utf8.count <= 256, !value.contains("\0") else { throw WorkspaceEncryptionError.weakPassphrase }
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func canonical(_ header: Header) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(header)
    }
    /// Same standard primitive and 32-byte key length as v1; bounded iteration
    /// count is checked before processing an untrusted envelope.
    private static func deriveKey(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passwordBytes = Array(passphrase.utf8)
        var derived = Data(count: 32)
        defer { derived.resetBytes(in: 0..<derived.count) }
        let result = derived.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { saltBytes in
                passwordBytes.withUnsafeBufferPointer { password in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        password.baseAddress.map { UnsafePointer<CChar>(OpaquePointer($0)) }, passwordBytes.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                        output.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard result == kCCSuccess else { throw WorkspaceEncryptionError.cryptoFailure }
        return SymmetricKey(data: derived)
    }
}
