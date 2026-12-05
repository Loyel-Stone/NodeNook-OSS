import Darwin
import Foundation

@MainActor public protocol NodeConfigurationStorage {
    func load() throws -> [NodeConfiguration]?
    func save(_ configurations: [NodeConfiguration]) throws
}

/// Only non-sensitive, explicitly typed configuration. Never encodes tokens or key bytes.
@MainActor public struct JSONNodeConfigurationStorage: NodeConfigurationStorage {
    public let directory: URL
    public var file: URL { directory.appendingPathComponent("nodes.json") }
    private struct Document: Codable { let version: Int; let nodes: [NodeConfiguration] }
    public init(directory: URL) { self.directory = directory }

    public func load() throws -> [NodeConfiguration]? {
        do {
            guard let directoryFD = try openDirectory(create: false) else { return nil }
            defer { close(directoryFD) }
            let fd = openat(directoryFD, "nodes.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0, errno == ENOENT { return nil }
            guard fd >= 0 else { throw failure }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= 1_048_576 else { throw failure }
            let data = try handle.readToEnd() ?? Data()
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.version == 1, document.nodes.count <= 100,
                  Set(document.nodes.map(\.id)).count == document.nodes.count else { throw failure }
            for node in document.nodes { try node.validate() }
            return document.nodes
        } catch { throw failure }
    }

    public func save(_ configurations: [NodeConfiguration]) throws {
        guard configurations.count <= 100, Set(configurations.map(\.id)).count == configurations.count else { throw failure }
        for node in configurations { try node.validate() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Document(version: 1, nodes: configurations))
        guard data.count <= 1_048_576 else { throw failure }
        do {
            guard let directoryFD = try openDirectory(create: true) else { throw failure }
            defer { close(directoryFD) }
            guard fchmod(directoryFD, 0o700) == 0 else { throw failure }
            var existing = stat()
            let found = fstatat(directoryFD, "nodes.json", &existing, AT_SYMLINK_NOFOLLOW)
            guard found == 0 ? existing.st_mode & S_IFMT == S_IFREG : errno == ENOENT else { throw failure }
            let temporary = ".nodes-" + UUID().uuidString
            defer { unlinkat(directoryFD, temporary, 0) }
            let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw failure }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do { try handle.write(contentsOf: data); try handle.synchronize(); try handle.close() }
            catch { try? handle.close(); throw failure }
            guard renameat(directoryFD, temporary, directoryFD, "nodes.json") == 0 else { throw failure }
        } catch { throw failure }
    }

    private func openDirectory(create: Bool) throws -> Int32? {
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        // lstat distinguishes a missing directory from a dangling directory symlink.
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            if !create, errno == ENOENT { return nil }
            throw failure
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw failure }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw failure }
        return fd
    }

    private var failure: NodeNookError {
        .storage(L10n.text("本地服务器配置无法读取或保存。原文件不会被自动重置；请检查 .local/nodes.json 的格式与访问权限。"))
    }
}
