import Darwin
import Foundation

/// Dedicated cache only. Walk parents with O_NOFOLLOW, owner-only files, atomic replacement and a short cross-process lock.
struct DropCache: Sendable {
    let directory: URL
    private let maximumBytes = 1_500_000
    func load(_ family: DropFamily, now: Date = Date()) throws -> DropReceipt? {
        guard let dir = try directoryFD(create: false) else { return nil }
        defer { close(dir) }
        return try read(family, at: dir, now: now)
    }
    func reserve(_ family: DropFamily, now: Date) throws -> DropReceipt {
        try locked { dir in
            let old = try read(family, at: dir, now: now)
            if let old, now < old.nextUpdate {
                throw DropError.cooling(old.nextUpdate)
            }
            let receipt = DropReceipt(family: family, attemptID: UUID(), attemptedAt: now,
                downloadedAt: old?.downloadedAt, raw: old?.raw, pending: true, failed: false)
            try write(receipt, at: dir)
            return receipt
        }
    }
    func complete(_ attempt: DropReceipt, raw: Data?, now: Date, retry: Date? = nil) throws {
        try locked { dir in
            guard var receipt = try read(attempt.family, at: dir, now: now), receipt.attemptID == attempt.attemptID else { throw DropError.cache }
            receipt.pending = false; receipt.failed = raw == nil
            receipt.retryNotBefore = retry
            if let raw { receipt.raw = raw; receipt.downloadedAt = now }
            try write(receipt, at: dir)
        }
    }
    private func read(_ family: DropFamily, at dir: Int32, now: Date) throws -> DropReceipt? {
        let fd = openat(dir, filename(family), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw DropError.cache }
        defer { close(fd) }
        try validate(fd, maximum: maximumBytes)
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try h.read(upToCount: maximumBytes + 1), data.count <= maximumBytes,
            let value = try? JSONDecoder().decode(DropReceipt.self, from: data), value.version == 1, value.family == family,
            validDate(value.attemptedAt), value.downloadedAt.map(validDate) ?? true, value.retryNotBefore.map(validDate) ?? true,
            value.attemptedAt <= now.addingTimeInterval(300), value.downloadedAt.map({ $0 <= now.addingTimeInterval(300) }) ?? true,
            value.retryNotBefore.map({ $0 <= now.addingTimeInterval(31_622_400) }) ?? true,
            (value.raw == nil) == (value.downloadedAt == nil), value.raw.map({ $0.count <= IPRequestPolicy.maximumBytes }) ?? true
        else { throw DropError.cache }
        return value
    }
    private func write(_ value: DropReceipt, at dir: Int32) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= maximumBytes else { throw DropError.cache }
        let destination = filename(value.family)
        var info = stat()
        if fstatat(dir, destination, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { throw DropError.cache }
        } else if errno != ENOENT { throw DropError.cache }
        let temp = ".drop-" + UUID().uuidString
        defer { unlinkat(dir, temp, 0) }
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DropError.cache }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try h.write(contentsOf: data); try h.synchronize(); try h.close() }
        catch { try? h.close(); throw DropError.cache }
        guard renameat(dir, temp, dir, destination) == 0 else { throw DropError.cache }
    }
    private func locked<T>(_ body: (Int32) throws -> T) throws -> T {
        guard let dir = try directoryFD(create: true) else { throw DropError.cache }
        defer { close(dir) }
        let fd = openat(dir, ".download.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw DropError.cache }
        defer { close(fd) }
        try validate(fd, maximum: 0)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw DropError.cache }
        defer { _ = flock(fd, LOCK_UN) }
        return try body(dir)
    }
    private func validate(_ fd: Int32, maximum: Int) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
            info.st_mode & 0o077 == 0, info.st_size >= 0, info.st_size <= maximum else { throw DropError.cache }
    }
    private func directoryFD(create: Bool) throws -> Int32? {
        var fd = open("/", O_RDONLY | O_DIRECTORY)
        guard fd >= 0, directory.isFileURL else { if fd >= 0 { close(fd) }; throw DropError.cache }
        do {
            // Foundation standardization rewrites physical /private/var paths to
            // the /var symlink on macOS. Preserve the caller's physical components
            // so O_NOFOLLOW can validate each one without reintroducing an alias.
            for name in directory.pathComponents.dropFirst() {
                var next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else { throw DropError.cache }
                    next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                }
                if next < 0, errno == ENOENT, !create { close(fd); return nil }
                guard next >= 0 else { throw DropError.cache }
                close(fd); fd = next
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { throw DropError.cache }
            if create { guard fchmod(fd, 0o700) == 0 else { throw DropError.cache } }
            else { guard info.st_mode & 0o077 == 0 else { throw DropError.cache } }
            return fd
        } catch { close(fd); throw DropError.cache }
    }
    private func validDate(_ date: Date) -> Bool { date.timeIntervalSince1970.isFinite && date.timeIntervalSince1970 >= 1_577_836_800 }
    private func filename(_ family: DropFamily) -> String { "drop-" + family.rawValue + ".json" }
}
