import CoreFoundation
import Foundation

public enum DropFamily: String, Codable, Sendable, CaseIterable {
    case v4, v6
    public init(_ ip: PublicIP) { self = ip.isIPv6 ? .v6 : .v4 }
    public var title: String { self == .v4 ? "IPv4" : "IPv6" }
    public var source: URL { URL(string: "https://www.spamhaus.org/drop/drop_" + rawValue + ".json")! }
}

public enum DropError: Error, LocalizedError, Sendable, Equatable {
    case format, cache, outdated, cooling(Date), interrupted
    public var errorDescription: String? {
        switch self {
        case .format: L10n.text("名单格式或元数据无法核验，没有据此作出判断。")
        case .cache: L10n.text("本地名单缓存无法安全读取或保存。请检查缓存文件；不会自动重置或继续使用损坏数据。")
        case .outdated: L10n.text("名单已过期，不能提供有效的当前判断。")
        case .cooling(let date): L10n.text("该名单下次可更新：") + date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(Locale(identifier: L10n.resolvedLanguage)))
        case .interrupted: L10n.text("最近一次更新失败或未完成，不能据此提供有效的当前判断。")
        }
    }
}

public struct DropEntry: Equatable, Sendable {
    public let cidr: String
    public let sblID: String
    public let registry: String
    let range: IPPrefix
}

public struct DropList: Sendable {
    public static let lifetime: TimeInterval = 93_600 // 26 h, consistent with the official JSON-to-TXT example.
    public let family: DropFamily
    public let generatedAt: Date
    public let copyright: String
    public let terms: String
    public let byteCount: Int
    public let entries: [DropEntry]
    public var expiresAt: Date { generatedAt.addingTimeInterval(Self.lifetime) }
    public func fresh(at date: Date) -> Bool { date >= generatedAt.addingTimeInterval(-300) && date < expiresAt }
    public func matches(_ ip: PublicIP) -> [DropEntry] {
        guard DropFamily(ip) == family else { return [] }
        return entries.filter { $0.range.contains(ip.bytes) }.sorted {
            $0.range.length == $1.range.length ? $0.cidr < $1.cidr : $0.range.length > $1.range.length
        }
    }
    public static func parse(_ raw: Data, family: DropFamily, now: Date = Date()) throws -> DropList {
        guard !raw.isEmpty, raw.count <= IPRequestPolicy.maximumBytes, String(data: raw, encoding: .utf8) != nil else { throw DropError.format }
        var lines = raw.split(separator: 10, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard (2...50_001).contains(lines.count), lines.allSatisfy({ !$0.isEmpty && $0.count <= 4096 }),
            let tail = lines.last,
            let meta = try? JSONSerialization.jsonObject(with: Data(tail)) as? [String: Any],
            Set(meta.keys) == Set(["type", "timestamp", "size", "records", "copyright", "terms"]),
            meta["type"] as? String == "metadata",
            let epoch = integer(meta["timestamp"]), epoch >= 1_577_836_800,
            Double(epoch) <= now.timeIntervalSince1970 + 300,
            let count = integer(meta["records"]), count == lines.count - 1,
            let size = integer(meta["size"]), size == lines.dropLast().reduce(0, { $0 + $1.count + 1 }),
            let copyright = meta["copyright"] as? String, copyright.count <= 512,
            copyright.contains("The Spamhaus Project"), !copyright.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            meta["terms"] as? String == "https://www.spamhaus.org/drop/terms/" else { throw DropError.format }
        var entries: [DropEntry] = [], seen: Set<String> = []
        for line in lines.dropLast() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                Set(row.keys) == Set(["cidr", "sblid", "rir"]),
                let cidr = row["cidr"] as? String, let prefix = IPPrefix(cidr), prefix.text == cidr, prefix.length > 0,
                prefix.bytes.count == (family == .v4 ? 4 : 16),
                (try? PublicIP(String(cidr.split(separator: "/")[0]))) != nil,
                let sbl = row["sblid"] as? String, sbl.hasPrefix("SBL"), (4...20).contains(sbl.count),
                sbl.dropFirst(3).utf8.allSatisfy({ (48...57).contains($0) }),
                let registry = row["rir"] as? String, ["arin", "ripencc", "apnic", "lacnic", "afrinic"].contains(registry),
                // The official feed can associate one CIDR with several SBL records.
                // Preserve each source record; reject only an identical repeated record.
                seen.insert(cidr + "|" + sbl + "|" + registry).inserted else { throw DropError.format }
            entries.append(DropEntry(cidr: cidr, sblID: sbl, registry: registry, range: prefix))
        }
        return DropList(family: family, generatedAt: Date(timeIntervalSince1970: Double(epoch)), copyright: copyright,
            terms: "https://www.spamhaus.org/drop/terms/", byteCount: raw.count, entries: entries)
    }
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.doubleValue.isFinite, number.doubleValue >= 0, number.doubleValue < Double(Int.max),
            number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.intValue
    }
}

/// A cache receipt contains the official bytes and download timing only, never a queried IP or match history.
struct DropReceipt: Codable, Sendable {
    var version = 1
    let family: DropFamily
    let attemptID: UUID
    let attemptedAt: Date
    var downloadedAt: Date?
    var raw: Data?
    var pending: Bool
    var failed: Bool
    var retryNotBefore: Date? = nil
    var nextUpdate: Date { max(attemptedAt.addingTimeInterval(86_400), retryNotBefore ?? .distantPast) }
}

public struct DropSnapshot: Sendable {
    public let family: DropFamily
    public let list: DropList?
    public let downloadedAt: Date?
    public let nextUpdate: Date?
    public let interrupted: Bool
}

public protocol DropProviding: Sendable {
    func read(_ family: DropFamily, now: Date) async throws -> DropSnapshot
    func update(_ family: DropFamily, now: Date) async throws -> DropSnapshot
}

public actor DropRepository: DropProviding {
    public static let shared = DropRepository(directory: defaultDirectory)
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NodeNookPublic/drop-cache", isDirectory: true)
    }
    private let storage: DropCache
    private let transport: any IPQueryTransport
    public init(directory: URL, transport: any IPQueryTransport = IPHTTPSession()) {
        storage = DropCache(directory: directory); self.transport = transport
    }
    public func read(_ family: DropFamily, now: Date) throws -> DropSnapshot {
        try snapshot(storage.load(family, now: now), family: family, now: now)
    }
    public func update(_ family: DropFamily, now: Date) async throws -> DropSnapshot {
        try Task.checkCancellation()
        let receipt = try storage.reserve(family, now: now) // Durable, cross-window/process reservation BEFORE any request.
        do {
            let response = try await transport.send(IPRequestPolicy.request(family.source))
            try Task.checkCancellation()
            try IPRequestPolicy.validate(response, allowDROP: true)
            let list = try DropList.parse(response.data, family: family, now: now)
            guard list.fresh(at: now) else { throw DropError.outdated }
            try storage.complete(receipt, raw: response.data, now: now)
            return try read(family, now: now)
        } catch {
            let retry: Date?
            if case IPCheckError.rateLimited(let seconds) = error {
                retry = now.addingTimeInterval(TimeInterval(min(seconds, 31_536_000)))
            } else { retry = nil }
            try storage.complete(receipt, raw: nil, now: now, retry: retry)
            throw error
        }
    }
    private func snapshot(_ receipt: DropReceipt?, family: DropFamily, now: Date) throws -> DropSnapshot {
        guard let receipt else { return DropSnapshot(family: family, list: nil, downloadedAt: nil, nextUpdate: nil, interrupted: false) }
        let list = try receipt.raw.map { try DropList.parse($0, family: family, now: now) }
        return DropSnapshot(family: family, list: list, downloadedAt: receipt.downloadedAt,
            nextUpdate: receipt.nextUpdate, interrupted: receipt.pending || receipt.failed)
    }
}
