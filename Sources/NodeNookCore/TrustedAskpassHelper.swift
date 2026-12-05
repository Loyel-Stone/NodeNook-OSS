import CryptoKit
import Darwin
import Foundation
import Security

/// Immutable identity of the reviewed executable, NOT an arbitrary executable URL.
/// Local candidates bind the helper to the running signed bundle and its sealed digest.
struct TrustedAskpassHelper: Sendable {
    static let signingIdentifier = "org.nodenook.public.Askpass"
    private static let applicationIdentifier = "org.nodenook.public"
    let url: URL
    private let sha256: String
    private let device: dev_t
    private let inode: ino_t
    private let requirement: String

    static func production(_ url: URL) throws -> Self {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == applicationIdentifier,
              url == bundle.bundleURL.appendingPathComponent("Contents/MacOS/NodeNookAskpass") else {
            throw SSHIdentityError.untrustedHelper
        }
        // Validate the complete resource seal, then bind the bundle on disk to the
        // actual running process. A same-named replacement cannot inherit trust.
        var code: SecStaticCode?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else {
            throw SSHIdentityError.untrustedHelper
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              fields[kSecCodeInfoIdentifier as String] as? String == applicationIdentifier,
              let hash = fields[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else {
            throw SSHIdentityError.untrustedHelper
        }
        let cdhash = hash.map { String(format: "%02x", $0) }.joined()
        let requirement = try codeRequirement("identifier \"" + applicationIdentifier + "\" and cdhash H\"" + cdhash + "\"")
        var running: SecCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              let digestURL = bundle.url(forResource: "public-helper", withExtension: "sha256"),
              let digest = try? String(contentsOf: digestURL, encoding: .utf8),
              digest.hasSuffix("\n") else { throw SSHIdentityError.untrustedHelper }
        return try isolatedQA(url, expectedBuildSHA256: String(digest.dropLast()))
    }

    static func signedRequirement(_ url: URL, identifier: String, certificateSHA256: String) throws -> String {
        var code: SecStaticCode?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { throw SSHIdentityError.untrustedHelper }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == identifier,
              let leaf = (fields[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
              identityHex(SecCertificateCopyData(leaf) as Data) == certificateSHA256,
              let cdhash = fields[kSecCodeInfoUnique as String] as? Data, !cdhash.isEmpty else {
            throw SSHIdentityError.untrustedHelper
        }
        let hash = cdhash.map { String(format: "%02x", $0) }.joined()
        // macOS requirement syntax uses a SHA-1 certificate selector. The independent
        // release pin above is still checked against the certificate's full SHA-256.
        let selector = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let requirement = "identifier \"" + identifier + "\" and cdhash H\"" + hash + "\" and certificate leaf = H\"" + selector + "\""
        guard SecStaticCodeCheckValidity(code, strict, try codeRequirement(requirement)) == errSecSuccess else {
            throw SSHIdentityError.untrustedHelper
        }
        return requirement
    }

    static func isolatedQA(_ url: URL, expectedBuildSHA256: String) throws -> Self {
        guard expectedBuildSHA256.count == 64,
              expectedBuildSHA256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw SSHIdentityError.untrustedHelper }
        let file = try snapshot(url)
        guard file.sha == expectedBuildSHA256 else { throw SSHIdentityError.untrustedHelper }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess else { throw SSHIdentityError.untrustedHelper }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == signingIdentifier,
              let cdhash = fields[kSecCodeInfoUnique as String] as? Data, !cdhash.isEmpty else { throw SSHIdentityError.untrustedHelper }
        let hash = cdhash.map { String(format: "%02x", $0) }.joined()
        let result = Self(url: url, sha256: file.sha, device: file.device, inode: file.inode,
                          requirement: "identifier \"" + signingIdentifier + "\" and cdhash H\"" + hash + "\"")
        try result.revalidate()
        return result
    }

    func revalidate() throws {
        let now = try Self.snapshot(url)
        guard now.sha == sha256, now.device == device, now.inode == inode else { throw SSHIdentityError.untrustedHelper }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), try Self.codeRequirement(requirement)) == errSecSuccess else { throw SSHIdentityError.untrustedHelper }
    }

    /// Authenticate the socket's actual running code immediately BEFORE sending a secret.
    /// The kernel audit token includes PID generation; a pathname or reused PID is not identity.
    func acceptsPeer(socket: Int32) -> Bool {
        do {
            try revalidate()
            var token = audit_token_t()
            var size = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
                  size == MemoryLayout<audit_token_t>.size else { return false }
            let audit = withUnsafeBytes(of: &token) { Data($0) }
            var guest: SecCode?
            guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit as String: audit] as CFDictionary, [], &guest) == errSecSuccess,
                  let guest else { return false }
            return SecCodeCheckValidity(guest, SecCSFlags(rawValue: kSecCSStrictValidate), try Self.codeRequirement(requirement)) == errSecSuccess
        } catch { return false }
    }

    private static func codeRequirement(_ requirement: String) throws -> SecRequirement {
        var value: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &value) == errSecSuccess, let value else { throw SSHIdentityError.untrustedHelper }
        return value
    }

    private static func snapshot(_ url: URL) throws -> (sha: String, device: dev_t, inode: ino_t) {
        let filePath = url.path
        // Foundation normalizes the physical /private/tmp path to its /tmp alias.
        // Compare against the physical path so this still rejects symlink traversal.
        guard url.isFileURL, let physical = realpath(filePath, nil) else { throw SSHIdentityError.untrustedHelper }
        defer { free(physical) }
        guard String(cString: physical) == filePath else { throw SSHIdentityError.untrustedHelper }
        let fd = open(filePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SSHIdentityError.untrustedHelper }
        defer { close(fd) }
        var before = stat(), after = stat(), path = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_uid == geteuid() || before.st_uid == 0,
              before.st_mode & 0o6022 == 0, before.st_mode & 0o111 != 0,
              before.st_size > 0, before.st_size <= 64 * 1024 * 1024 else { throw SSHIdentityError.untrustedHelper }
        let data: Data
        do { data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(before.st_size) + 1) ?? Data() }
        catch { throw SSHIdentityError.untrustedHelper }
        guard fstat(fd, &after) == 0, lstat(filePath, &path) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, data.count == before.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              path.st_dev == before.st_dev, path.st_ino == before.st_ino,
              path.st_mode & S_IFMT == S_IFREG else { throw SSHIdentityError.untrustedHelper }
        return (identityHex(data), before.st_dev, before.st_ino)
    }
}

/// Local package verification only; never opens credentials or a network connection.
public enum PublicHelperValidation {
    public static func check() throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/NodeNookAskpass")
        let identity = try TrustedAskpassHelper.production(helper)
        try identity.revalidate()
    }
}
