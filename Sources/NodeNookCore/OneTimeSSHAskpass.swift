import Darwin
import Foundation

/// Owns one copy of the UTF-8 bytes. UI String/OS/OpenSSH copies cannot be promised erased.
public final class MaintenanceSecret: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let lock = NSLock()
    private var data: Data
    public init(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 1024,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MaintenanceError.invalidPassword
        }
        data = Data(value.utf8)
    }
    init(copying secret: MaintenanceSecret) throws { data = try secret.bytes() }
    func bytes() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard !data.isEmpty else { throw MaintenanceError.expired }
        return data
    }
    public func clear() {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            if let address = bytes.baseAddress { _ = memset_s(address, bytes.count, 0, bytes.count) }
        }
        data.removeAll(keepingCapacity: false)
    }
    deinit { clear() }
    public var description: String { "<temporary credential redacted>" }
    public var debugDescription: String { description }
}

private func unixAddress(_ path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [UInt8(0)]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw MaintenanceError.localTransport }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
}

private func physicalPathMatches(_ path: String) -> Bool {
    guard let resolved = realpath(path, nil) else { return false }
    defer { free(resolved) }
    return String(cString: resolved) == path
}

private func parentProcess(_ pid: pid_t) -> pid_t? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}

/// One Unix socket, one helper child, one password response; no secret file or environment variable.
final class OneTimePasswordBroker: @unchecked Sendable {
    let socketURL: URL
    private let listener: Int32
    private let secret: MaintenanceSecret
    private let trustedIdentity: TrustedAskpassHelper?
    private let temporarySocketDirectory: URL?
    private let lock = NSLock()
    private let worker = DispatchGroup()
    private var expectedSSH: pid_t = 0
    private var closed = false
    private var used = false

    init(directory: URL, secret: MaintenanceSecret, trustedIdentity: TrustedAskpassHelper? = nil) throws {
        self.trustedIdentity = trustedIdentity
        let proposed = directory.appendingPathComponent("ask.sock")
        if proposed.path.utf8.count + 1 > MemoryLayout.size(ofValue: sockaddr_un().sun_path) {
            // Long deployment paths must not force secrets into files/argv. Use
            // one atomic owner-only OS temporary directory for this socket only.
            let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            var metadata = stat()
            // Foundation may spell /private/tmp as /tmp; compare the actual
            // POSIX path and inode metadata, not Foundation's preferred alias.
            guard physicalPathMatches(base.path),
                  lstat(base.path, &metadata) == 0, metadata.st_uid == 0,
                  metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_mode & S_ISVTX != 0 else { throw MaintenanceError.localTransport }
            var pattern = Array(base.appendingPathComponent("nn-ask-XXXXXX").path.utf8CString)
            guard let path = mkdtemp(&pattern) else { throw MaintenanceError.localTransport }
            let temporary = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            guard lstat(temporary.path, &metadata) == 0, metadata.st_uid == geteuid(),
                  metadata.st_mode & 0o777 == 0o700, metadata.st_mode & S_IFMT == S_IFDIR,
                  physicalPathMatches(temporary.path) else {
                _ = rmdir(temporary.path); throw MaintenanceError.localTransport
            }
            temporarySocketDirectory = temporary
            socketURL = temporary.appendingPathComponent("ask.sock")
        } else {
            temporarySocketDirectory = nil
            socketURL = proposed
        }
        self.secret = secret
        var address = try unixAddress(socketURL.path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else {
            if let temporarySocketDirectory { _ = rmdir(temporarySocketDirectory.path) }
            throw MaintenanceError.localTransport
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0, chmod(socketURL.path, 0o600) == 0, listen(listener, 1) == 0 else {
            close(listener); try? FileManager.default.removeItem(at: socketURL)
            if let temporarySocketDirectory { _ = rmdir(temporarySocketDirectory.path) }
            throw MaintenanceError.localTransport
        }
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
    }
    func start(sshPID: pid_t) {
        lock.lock(); expectedSSH = sshPID; lock.unlock()
        worker.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in serve(); worker.leave() }
    }
    private func serve() {
        let deadline = Date().addingTimeInterval(8)
        while true {
            lock.lock(); let stopped = closed; lock.unlock()
            guard !stopped, Date() < deadline else { return }
            var wait = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            if poll(&wait, 1, 100) > 0 { break }
        }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        defer { close(client) }
        var uid: uid_t = 0, gid: gid_t = 0, peer: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(client, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0 else { return }
        // For protected identities, parent/UID checks alone cannot identify the
        // Askpass code. Authenticate the live peer before consuming or sending.
        guard trustedIdentity?.acceptsPeer(socket: client) ?? true else { return }
        lock.lock()
        let allowed = !closed && !used && expectedSSH > 0 && parentProcess(peer) == expectedSSH
        if allowed { used = true }
        lock.unlock()
        guard allowed, var value = try? secret.bytes() else { return }
        defer { value.resetBytes(in: 0..<value.count); secret.clear() }
        var noSignal: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        value.append(10)
        _ = value.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }
    }
    func stop() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true; lock.unlock()
        worker.wait()
        close(listener)
        secret.clear()
        try? FileManager.default.removeItem(at: socketURL)
        if let temporarySocketDirectory { _ = rmdir(temporarySocketDirectory.path) }
    }
    deinit { stop() }
}

public enum OneTimeSSHAskpass {
    /// Only entered by the dedicated executable; output is OpenSSH's private anonymous pipe.
    public static func run() -> Never {
        guard CommandLine.arguments.count == 2,
              let path = acceptedSocket(prompt: CommandLine.arguments[1], environment: ProcessInfo.processInfo.environment),
              let addressValue = try? unixAddress(path) else { exit(1) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { exit(1) }
        var address = addressValue
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard connected else { close(fd); exit(1) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { close(fd); exit(1) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 1026), count = 0
        while count < buffer.count {
            let received = buffer.withUnsafeMutableBytes { raw in recv(fd, raw.baseAddress!.advanced(by: count), raw.count - count, 0) }
            if received <= 0 { break }
            count += received
        }
        close(fd)
        guard count > 1, count <= 1025, buffer[count - 1] == 10 else {
            buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }; exit(1)
        }
        let written = buffer.withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, count) }
        buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        exit(written == count ? 0 : 1)
    }
    static func acceptedSocket(prompt: String, environment: [String: String]) -> String? {
        // Separate channels: encrypted-key unlock can never answer a server login prompt.
        if environment["NODENOOK_IDENTITY_ASKPASS_SOCKET"] == nil, prompt.hasSuffix("'s password: ") {
            return environment["NODENOOK_ASKPASS_SOCKET"]
        }
        if environment["NODENOOK_ASKPASS_SOCKET"] == nil,
           prompt.hasPrefix("Enter passphrase for key '"), prompt.hasSuffix("': ") {
            return environment["NODENOOK_IDENTITY_ASKPASS_SOCKET"]
        }
        return nil
    }
}
