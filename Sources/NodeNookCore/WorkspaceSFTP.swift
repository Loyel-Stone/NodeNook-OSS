import Darwin
import Foundation

public struct WorkspaceRemoteFile: Identifiable, Sendable {
    public enum Kind: Sendable { case directory, file, other }
    public let name: String
    public let kind: Kind
    public let bytes: UInt64?
    public let permissions: UInt32?
    public var id: String { name }
}

public struct WorkspaceRemoteDirectory: Sendable {
    public let path: String
    public let files: [WorkspaceRemoteFile]

    #if DEBUG
    public static let example = Self(path: "/srv/example", files: [
        .init(name: "releases", kind: .directory, bytes: nil, permissions: 0o755),
        .init(name: "shared", kind: .directory, bytes: nil, permissions: 0o750),
        .init(name: "README.txt", kind: .file, bytes: 1_822, permissions: 0o644),
        .init(name: "healthcheck.log", kind: .file, bytes: 9_642, permissions: 0o640),
    ])
    #endif
}

/// An explicit single-target file operation. No shell or wildcard interpretation.
public enum WorkspaceFileAction: Sendable {
    case browse(String)
    case upload(source: URL, destination: String, overwrite: Bool)
    case download(source: String, destination: URL, overwrite: Bool)
    case makeDirectory(String)
    case rename(source: String, destination: String)
    case remove(path: String, directory: Bool)

    var writesRemote: Bool {
        switch self {
        case .browse, .download: false
        default: true
        }
    }
}

public enum WorkspaceFileError: LocalizedError {
    case missing, denied, unsupported, rejected, invalidName
    public var errorDescription: String? {
        switch self {
        case .missing: L10n.text("远端文件或目录不存在。")
        case .denied: L10n.text("当前 SSH 用户没有文件访问权限。")
        case .unsupported: L10n.text("远端 SFTP 服务不支持这个操作。")
        case .rejected: L10n.text("远端拒绝文件操作。请检查目标是否已存在、是否可写或目录是否为空。")
        case .invalidName: L10n.text("请输入一个有效的文件或目录名称。")
        }
    }
}

public enum WorkspaceRemotePath {
    public static func child(_ name: String, in path: String) throws -> String {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.utf8.contains(0), name.utf8.count <= 255 else { throw WorkspaceFileError.invalidName }
        return (path == "/" ? "" : path) + "/" + name
    }

    public static func parent(of path: String) -> String {
        let value = path.split(separator: "/").dropLast().joined(separator: "/")
        return "/" + value
    }
}

enum WorkspaceSFTP {
    static func perform(_ action: WorkspaceFileAction, on server: NodeConfiguration,
                        password: Data?, readBackIn: String?) async throws -> WorkspaceRemoteDirectory? {
        let cancellation = SFTPCancellation()
        return try await withTaskCancellationHandler {
            try await Task.detached {
                if cancellation.cancelled { throw MaintenanceError.cancelled }
                var client = try SFTPClient(server: server, password: password, cancellation: cancellation)
                defer { client.close() }
                return try client.perform(action, readBackIn: readBackIn)
            }.value
        } onCancel: { cancellation.cancel() }
    }

    #if DEBUG
    /// Runs the platform subsystem over local pipes for protocol regressions.
    static func exerciseLocalSubsystem(in directory: URL, actions: [WorkspaceFileAction], readBackIn: String? = nil) throws -> [WorkspaceRemoteDirectory] {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        child.currentDirectoryURL = directory
        var client = try SFTPClient(process: child, launch: nil, cancellation: SFTPCancellation())
        defer { client.close() }
        return try actions.compactMap { try client.perform($0, readBackIn: readBackIn) }
    }
    #endif
}

private final class SFTPCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

/// SFTP v3 over the system OpenSSH subsystem. Decode binary names and attributes
/// directly, rather than interpreting the locale-dependent text of the sftp CLI.
private struct SFTPClient {
    private let process: Process
    private let launch: PublicSSHLaunch?
    private let input: FileHandle
    private let output: FileHandle
    private let errors: FileHandle
    private let diagnostics: PublicSSHDiagnostics
    private let cancellation: SFTPCancellation
    private let deadline = ProcessInfo.processInfo.systemUptime + 240
    private var id: UInt32 = 0
    private var extensions: Set<String> = []
    private let maxPacket = 1_048_576
    private let block = 32_768
    // One bounded window per file. Keep SSH backpressure and packet IDs local
    // to this subsystem, with a maximum of 1 MiB of transfer payload in flight.
    private let transferWindow = 32

    init(server: NodeConfiguration, password: Data?, cancellation: SFTPCancellation) throws {
        let launch = try PublicSSHLaunch(configuration: server, password: password, mode: .sftp)
        let process = Process()
        launch.configure(process)
        try self.init(process: process, launch: launch, cancellation: cancellation)
    }

    init(process: Process, launch: PublicSSHLaunch?, cancellation: SFTPCancellation) throws {
        self.process = process
        self.launch = launch
        self.cancellation = cancellation
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors = stderr.fileHandleForReading
        diagnostics = PublicSSHDiagnostics()
        errors.readabilityHandler = { [diagnostics] channel in
            let data = channel.availableData
            if data.isEmpty { channel.readabilityHandler = nil } else { diagnostics.append(data) }
        }
        do {
            guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
                  fcntl(input.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
                  fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw MaintenanceError.localTransport }
            try process.run()
            launch?.authenticate(processID: process.processIdentifier)
            try send(type: 1, body: SFTPFields.number(3))
            var (type, fields) = try receive()
            guard type == 2, try fields.number() == 3 else { throw WorkspaceFileError.unsupported }
            while !fields.empty {
                extensions.insert(try fields.string())
                _ = try fields.blob()
            }
        } catch {
            close()
            throw error
        }
    }

    func close() {
        errors.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
            let process = process
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            }
        }
        try? input.close()
        try? output.close()
        launch?.close()
    }

    mutating func perform(_ action: WorkspaceFileAction, readBackIn: String?) throws -> WorkspaceRemoteDirectory? {
        switch action {
        case .browse(let path): return try browse(path)
        case let .upload(source, destination, overwrite): try upload(source, to: destination, overwrite: overwrite)
        case let .download(source, destination, overwrite): try download(source, to: destination, overwrite: overwrite)
        case .makeDirectory(let path): _ = try request(14, SFTPFields.string(path) + SFTPFields.number(0))
        case let .rename(source, destination): _ = try request(18, SFTPFields.string(source) + SFTPFields.string(destination))
        case let .remove(path, directory): _ = try request(directory ? 15 : 13, SFTPFields.string(path))
        }
        // The mutation was acknowledged. Use the authenticated channel already open
        // to refresh; a failed readback does not turn this into a failed write.
        if action.writesRemote, let readBackIn { return try? browse(readBackIn) }
        return nil
    }

    private mutating func browse(_ path: String) throws -> WorkspaceRemoteDirectory {
        var (_, names) = try request(16, SFTPFields.string(path.isEmpty ? "." : path), expect: 104)
        guard try names.number() == 1 else { throw NodeNookError.invalidResponse }
        let absolute = try names.string()
        guard absolute.hasPrefix("/"), !absolute.utf8.contains(0) else { throw NodeNookError.invalidResponse }
        let handle = try open(11, SFTPFields.string(absolute))
        defer { try? release(handle) }
        var files: [WorkspaceRemoteFile] = []
        var seen: Set<String> = []
        while true {
            let (type, reply) = try request(12, SFTPFields.blob(handle), expect: 104, eof: true)
            if type == 101 { break }
            var payload = reply
            let number = try payload.number()
            guard number > 0, number <= 10_000, files.count + Int(number) <= 10_000 else { throw NodeNookError.responseTooLarge }
            for _ in 0..<number {
                let nameData = try payload.blob()
                _ = try payload.blob() // longname is presentation text, never used as a path
                let attrs = try payload.attributes()
                guard let name = String(data: nameData, encoding: .utf8), name != ".", name != ".." else { continue }
                _ = try WorkspaceRemotePath.child(name, in: absolute)
                guard seen.insert(name).inserted else { continue }
                let kind: WorkspaceRemoteFile.Kind
                switch attrs.permissions.map({ $0 & 0o170000 }) {
                case 0o040000: kind = .directory
                case 0o100000: kind = .file
                default: kind = .other
                }
                files.append(WorkspaceRemoteFile(name: name, kind: kind, bytes: attrs.bytes,
                                                 permissions: attrs.permissions.map { $0 & 0o7777 }))
            }
        }
        return WorkspaceRemoteDirectory(path: absolute, files: files.sorted {
            if ($0.kind == .directory) != ($1.kind == .directory) { return $0.kind == .directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        })
    }

    private mutating func upload(_ source: URL, to destination: String, overwrite: Bool) throws {
        let localFD = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard localFD >= 0 else { throw WorkspaceFileError.rejected }
        let local = FileHandle(fileDescriptor: localFD, closeOnDealloc: true)
        defer { try? local.close() }
        var info = stat()
        guard fstat(localFD, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw WorkspaceFileError.rejected }
        if overwrite, !extensions.contains("posix-rename@openssh.com") { throw WorkspaceFileError.unsupported }
        let temporary = try WorkspaceRemotePath.child(".nodenook-upload-" + UUID().uuidString,
                                                       in: WorkspaceRemotePath.parent(of: destination))
        // WRITE | CREAT | EXCL, and server-side 0600 for the upload staging file.
        let attributes = SFTPFields.number(4) + SFTPFields.number(0o600)
        let handle = try open(3, SFTPFields.string(temporary) + SFTPFields.number(0x2a) + attributes)
        var openHandle = true
        var committed = false
        defer {
            if openHandle { try? release(handle) }
            if !committed { _ = try? request(13, SFTPFields.string(temporary)) }
        }
        let handleBytes = SFTPFields.blob(handle)
        var offset: UInt64 = 0
        while true {
            var pending: [UInt32] = []
            for _ in 0..<transferWindow {
                guard let data = try local.read(upToCount: block), !data.isEmpty else { break }
                pending.append(try sendRequest(6, handleBytes + SFTPFields.offset(offset) + SFTPFields.blob(data)))
                offset += UInt64(data.count)
            }
            guard !pending.isEmpty else { break }
            for reply in try receiveBatch(pending, expect: 101) { _ = try reply.get() }
        }
        try release(handle)
        openHandle = false
        let paths = SFTPFields.string(temporary) + SFTPFields.string(destination)
        if overwrite { _ = try request(200, SFTPFields.string("posix-rename@openssh.com") + paths) }
        else { _ = try request(18, paths) }
        committed = true
    }

    private mutating func download(_ source: String, to destination: URL, overwrite: Bool) throws {
        let handle = try open(3, SFTPFields.string(source) + SFTPFields.number(1) + SFTPFields.number(0))
        defer { try? release(handle) }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".nodenook-download-" + UUID().uuidString)
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkspaceFileError.rejected }
        let local = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? local.close(); try? FileManager.default.removeItem(at: temporary) }
        try downloadBlocks(handle: SFTPFields.blob(handle), to: local)
        try local.close()
        if overwrite {
            guard Darwin.rename(temporary.path, destination.path) == 0 else { throw WorkspaceFileError.rejected }
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    private mutating func downloadBlocks(handle: Data, to local: FileHandle) throws {
        let requestedSize = SFTPFields.number(UInt32(block))
        var offset: UInt64 = 0
        while true {
            var pending: [UInt32] = []
            for index in 0..<transferWindow {
                let position = offset + UInt64(index * block)
                pending.append(try sendRequest(5, handle + SFTPFields.offset(position) + requestedSize))
            }
            for response in try receiveBatch(pending, expect: 103, eof: true) {
                guard let data = try fileBlock(response.get(), limit: block) else { return }
                try local.write(contentsOf: data)
                offset += UInt64(data.count)
                // Some servers cap each DATA response below the requested size.
                // Fill that range before committing any later, speculative ranges.
                var remaining = block - data.count
                while remaining > 0 {
                    let read = try request(5, handle + SFTPFields.offset(offset) + SFTPFields.number(UInt32(remaining)),
                                           expect: 103, eof: true)
                    guard let tail = try fileBlock(read, limit: remaining) else { return }
                    try local.write(contentsOf: tail)
                    remaining -= tail.count
                    offset += UInt64(tail.count)
                }
            }
        }
    }

    private func fileBlock(_ response: (UInt8, SFTPFields), limit: Int) throws -> Data? {
        if response.0 == 101 { return nil }
        var content = response.1
        let data = try content.blob()
        guard !data.isEmpty, data.count <= limit else { throw NodeNookError.invalidResponse }
        return data
    }

    private mutating func open(_ type: UInt8, _ body: Data) throws -> Data {
        var (_, reply) = try request(type, body, expect: 102)
        return try reply.blob()
    }

    private mutating func release(_ handle: Data) throws { _ = try request(4, SFTPFields.blob(handle)) }

    private mutating func request(_ type: UInt8, _ body: Data, expect: UInt8 = 101, eof: Bool = false) throws -> (UInt8, SFTPFields) {
        let token = try sendRequest(type, body)
        var (reply, fields) = try receive()
        guard try fields.number() == token else { throw NodeNookError.invalidResponse }
        return try checkedReply(reply, fields, expect: expect, eof: eof)
    }

    private mutating func sendRequest(_ type: UInt8, _ body: Data) throws -> UInt32 {
        id &+= 1
        try send(type: type, body: SFTPFields.number(id) + body)
        return id
    }

    private func receiveBatch(_ tokens: [UInt32], expect: UInt8, eof: Bool = false) throws -> [Result<(UInt8, SFTPFields), Error>] {
        var remaining = Set(tokens)
        var replies: [UInt32: Result<(UInt8, SFTPFields), Error>] = [:]
        for _ in tokens {
            var (type, fields) = try receive()
            let token = try fields.number()
            guard remaining.remove(token) != nil else { throw NodeNookError.invalidResponse }
            // Drain the entire batch even when an individual operation failed,
            // so close and staging-file removal can still use the protocol stream.
            replies[token] = Result { try checkedReply(type, fields, expect: expect, eof: eof) }
        }
        return try tokens.map { token in
            guard let reply = replies[token] else { throw NodeNookError.invalidResponse }
            return reply
        }
    }

    private func checkedReply(_ reply: UInt8, _ payload: SFTPFields, expect: UInt8, eof: Bool) throws -> (UInt8, SFTPFields) {
        var fields = payload
        if reply == 101 {
            switch try fields.number() {
            case 0 where expect == 101, 1 where eof: return (reply, fields)
            case 2: throw WorkspaceFileError.missing
            case 3: throw WorkspaceFileError.denied
            case 8: throw WorkspaceFileError.unsupported
            default: throw WorkspaceFileError.rejected
            }
        }
        guard reply == expect else { throw NodeNookError.invalidResponse }
        return (reply, fields)
    }

    private func send(type: UInt8, body: Data) throws {
        let bytes = SFTPFields.number(UInt32(body.count + 1)) + Data([type]) + body
        let fd = input.fileDescriptor
        var start = 0
        while start < bytes.count {
            try ready(fd, Int16(POLLOUT))
            let length = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: start), bytes.count - start) }
            if length < 0, errno == EAGAIN || errno == EINTR { continue }
            guard length > 0 else { throw NodeNookError.transport }
            start += length
        }
    }

    private func receive() throws -> (UInt8, SFTPFields) {
        var header = SFTPFields(try read(4))
        let count = Int(try header.number())
        guard (1...maxPacket).contains(count) else { throw NodeNookError.invalidResponse }
        let packet = try read(count)
        return (packet[0], SFTPFields(Data(packet.dropFirst())))
    }

    private func read(_ total: Int) throws -> Data {
        let fd = output.fileDescriptor
        var data = Data(count: total)
        var start = 0
        while start < total {
            try ready(fd, Int16(POLLIN))
            let length = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!.advanced(by: start), total - start) }
            if length < 0, errno == EAGAIN || errno == EINTR { continue }
            guard length > 0 else {
                if !process.isRunning {
                    throw NodeNookError.ssh(diagnostics.failure(status: process.terminationStatus, proxy: launch?.usesProxyOrJump ?? false))
                }
                throw NodeNookError.transport
            }
            start += length
        }
        return data
    }

    private func ready(_ fd: Int32, _ events: Int16) throws {
        while !cancellation.cancelled {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw NodeNookError.timeout }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, 150)
            if result > 0 { return }
            if result < 0, errno != EINTR { throw NodeNookError.transport }
        }
        throw MaintenanceError.cancelled
    }
}

struct SFTPFields {
    private let data: Data
    private var cursor = 0
    var empty: Bool { cursor == data.count }
    init(_ data: Data) { self.data = data }
    static func number(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
    static func offset(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
    static func blob(_ value: Data) -> Data { number(UInt32(value.count)) + value }
    static func string(_ value: String) -> Data { blob(Data(value.utf8)) }
    mutating func number() throws -> UInt32 {
        try take(4).withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
    }
    mutating func blob() throws -> Data { try take(Int(number())) }
    mutating func string() throws -> String {
        guard let value = String(data: try blob(), encoding: .utf8) else { throw NodeNookError.invalidResponse }
        return value
    }
    mutating func attributes() throws -> (bytes: UInt64?, permissions: UInt32?) {
        let flags = try number()
        guard flags & ~0x8000000f == 0 else { throw NodeNookError.invalidResponse }
        let bytes = flags & 1 == 0 ? nil : try take(8).withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
        if flags & 2 != 0 { _ = try take(8) }
        let permissions = flags & 4 == 0 ? nil : try number()
        if flags & 8 != 0 { _ = try take(8) }
        if flags & 0x80000000 != 0 {
            let count = try number()
            guard count <= 1024 else { throw NodeNookError.invalidResponse }
            for _ in 0..<count { _ = try blob(); _ = try blob() }
        }
        return (bytes, permissions)
    }
    private mutating func take(_ count: Int) throws -> Data {
        guard count <= data.count - cursor else { throw NodeNookError.invalidResponse }
        defer { cursor += count }
        return data.subdata(in: cursor..<(cursor + count))
    }
}
