import Darwin
import Foundation

public struct WorkspaceBackupArchive: Codable, Equatable, Sendable {
    public static let expectedMarker = "NodeNookPublic-Workspace-v2"
    public static let maximumArchiveBytes = 2_097_152
    public let appMarker: String
    public let nodes: [NodeConfiguration]
    public init(nodes: [NodeConfiguration]) { appMarker = Self.expectedMarker; self.nodes = nodes }
    public func validate() throws {
        guard appMarker == Self.expectedMarker, nodes.count <= 100,
              Set(nodes.map(\.id)).count == nodes.count else { throw NodeNookError.storage(L10n.text("不支持的备份或重复服务器。")) }
        for node in nodes { try node.validate() }
    }
}
public enum LocalWorkspaceBackup {
    public static func encodeArchive(nodes: [NodeConfiguration]) throws -> Data {
        let archive = WorkspaceBackupArchive(nodes: nodes); try archive.validate()
        let data = try JSONEncoder().encode(archive)
        guard data.count <= WorkspaceBackupArchive.maximumArchiveBytes else { throw NodeNookError.responseTooLarge }
        return data
    }
    public static func decodeArchive(from data: Data) throws -> WorkspaceBackupArchive {
        guard data.count <= WorkspaceBackupArchive.maximumArchiveBytes else { throw NodeNookError.responseTooLarge }
        let archive = try JSONDecoder().decode(WorkspaceBackupArchive.self, from: data)
        try archive.validate(); return archive
    }
    /// Writes archive atomically with 0o600 permissions, refusing symlink targets.
    public static func write(data: Data, to destination: URL) throws {
        guard destination.isFileURL else { throw NodeNookError.storage(L10n.text("目标路径无效。")) }
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
        let dirFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else { throw NodeNookError.storage(L10n.text("无法打开目标导出目录。")) }
        defer { close(dirFD) }

        let filename = destination.lastPathComponent
        var existing = stat()
        if fstatat(dirFD, filename, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existing.st_mode & S_IFMT == S_IFREG else {
                throw NodeNookError.storage(L10n.text("拒绝覆盖符号链接或非常规文件。"))
            }
        }
        let tempName = ".nodenook-backup-" + UUID().uuidString
        defer { unlinkat(dirFD, tempName, 0) }
        let fd = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NodeNookError.storage(L10n.text("无法创建临时导出文件，请检查目录写入权限。")) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw NodeNookError.storage(L10n.text("写入备份文件失败。"))
        }
        guard renameat(dirFD, tempName, dirFD, filename) == 0 else {
            throw NodeNookError.storage(L10n.text("无法完成原子写入目标备份文件。"))
        }
    }

    /// Reads archive safely (rejecting symlinks and oversized files).
    public static func read(from source: URL) throws -> WorkspaceBackupArchive {
        try decodeArchive(from: readData(from: source, limit: WorkspaceBackupArchive.maximumArchiveBytes))
    }

    public static func readData(from source: URL, limit: Int) throws -> Data {
        guard (1...4_194_304).contains(limit) else { throw NodeNookError.responseTooLarge }
        guard source.isFileURL else { throw NodeNookError.storage(L10n.text("源文件路径无效。")) }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw NodeNookError.storage(L10n.text("无法打开所选备份文件（不支持符号链接）。")) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= limit else {
            throw NodeNookError.storage(L10n.text("所选文件不是合法的常规备份文件或体积超过 2 MiB。"))
        }
        let data = try handle.readToEnd() ?? Data()
        guard data.count <= limit else { throw NodeNookError.responseTooLarge }
        return data
    }

}
