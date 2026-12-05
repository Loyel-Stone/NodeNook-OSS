import Darwin
import Foundation

/// Release storage is independent of the bundle, current directory and development workspace.
public final class ReleaseDataDirectory {
    public let url: URL
    private let descriptor: Int32
    private init(url: URL, descriptor: Int32) { self.url = url; self.descriptor = descriptor }
    deinit { close(descriptor) }

    public static func open() throws -> ReleaseDataDirectory {
        try open(in: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func open(in home: URL) throws -> ReleaseDataDirectory {
        let failure = NodeNookError.storage(L10n.text("NodeNook 数据目录不安全或不可访问。请核对 Application Support 下的目录与权限。"))
        guard home.isFileURL, home.standardizedFileURL.path == home.path,
              home.resolvingSymlinksInPath().path == home.path else { throw failure }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let uid = geteuid()
        var descriptor = Darwin.open(home.path, flags)
        guard descriptor >= 0 else { throw failure }
        defer { if descriptor >= 0 { close(descriptor) } }
        var url = home
        func valid(_ fd: Int32, privateDirectory: Bool) -> Bool {
            var info = stat()
            return fstat(fd, &info) == 0 && info.st_uid == uid &&
                (privateDirectory ? info.st_mode & 0o7777 == 0o700 : info.st_mode & 0o022 == 0)
        }
        guard valid(descriptor, privateDirectory: false) else { throw failure }
        for component in ["Library", "Application Support", "NodeNookPublic"] {
            guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw failure }
            let child = openat(descriptor, component, flags)
            guard child >= 0 else { throw failure }
            close(descriptor)
            descriptor = child
            guard valid(descriptor, privateDirectory: component == "NodeNookPublic") else { throw failure }
            url.appendPathComponent(component, isDirectory: true)
        }
        var path = stat(), opened = stat()
        guard url.resolvingSymlinksInPath().path == url.path,
              lstat(url.path, &path) == 0, fstat(descriptor, &opened) == 0,
              path.st_dev == opened.st_dev, path.st_ino == opened.st_ino else { throw failure }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw NodeNookError.storage(L10n.text("此 NodeNook 数据目录已由另一个进程打开。"))
        }
        let openedDirectory = ReleaseDataDirectory(url: url, descriptor: descriptor)
        descriptor = -1
        return openedDirectory
    }
}
