import Foundation
import CoreFoundation

public enum IPSource: String, CaseIterable, Identifiable, Sendable {
    case registration, network, prefix
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .registration: L10n.text("注册信息 · 官方 RIR RDAP")
        case .network: L10n.text("路由信息 · RIPEstat Network Info")
        case .prefix: L10n.text("宣告机构 · RIPEstat Prefix Overview")
        }
    }
}

public enum IPQueryState: String, Sendable {
    case obtained = "已取得数据", notQueried = "尚未查询", insufficient = "无足够证据"
    case failed = "查询失败", needsConfiguration = "需要授权或配置", unavailable = "服务暂时不可用"
}

public struct IPRegistration: Equatable, Sendable {
    public let registry: RDAPRegistry
    public let networkName: String?
    public let registrant: String?
    public let country: String?
    public let start: String
    public let end: String
    public let changedAt: String?
}
public struct IPNetwork: Equatable, Sendable {
    public let prefix: String?
    public let asns: [UInt32]
}
public struct IPOrigin: Equatable, Sendable {
    public let asn: UInt32
    public let holder: String?
}
public struct IPPrefixOverview: Equatable, Sendable {
    public let prefix: String
    public let announced: Bool?
    public let origins: [IPOrigin]
}
public enum IPPayload: Equatable, Sendable {
    case registration(IPRegistration), network(IPNetwork), prefix(IPPrefixOverview)
}
public struct IPEvidence: Sendable {
    public let source: IPSource
    public let ip: PublicIP
    public let state: IPQueryState
    public let value: IPPayload?
    public let reason: String
    public let retrievedAt: Date
    public let sourceTime: String?
    public let cache: String
    public let endpoint: URL?
    init(source: IPSource, ip: PublicIP, state: IPQueryState, value: IPPayload? = nil,
         reason: String, retrievedAt: Date = Date(), sourceTime: String? = nil, cache: String = L10n.text("来源缓存状态未知"), endpoint: URL? = nil) {
        self.source = source; self.ip = ip; self.state = state; self.value = value
        self.reason = reason; self.retrievedAt = retrievedAt; self.sourceTime = sourceTime; self.cache = cache; self.endpoint = endpoint
    }
}

public protocol IPLookup: Sendable {
    func lookup(_ ip: PublicIP, source: IPSource, prefix: String?) async throws -> IPEvidence
}

public struct IPDataClient: IPLookup, Sendable {
    private let transport: any IPQueryTransport
    public init(transport: any IPQueryTransport = IPHTTPSession()) { self.transport = transport }
    private func read(_ url: URL) async throws -> (IPHTTPResponse, [String: Any]) {
        let request = IPRequestPolicy.request(url)
        guard IPRequestPolicy.allowed(request) else { throw IPCheckError.invalidIP }
        let response = try await transport.send(request)
        try Task.checkCancellation()
        try IPRequestPolicy.validate(response)
        guard let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw IPCheckError.invalidResponse }
        return (response, object)
    }
    public func lookup(_ ip: PublicIP, source: IPSource, prefix: String? = nil) async throws -> IPEvidence {
        if source == .registration {
            let url = URL(string: "https://data.iana.org/rdap/" + (ip.isIPv6 ? "ipv6" : "ipv4") + ".json")!
            let (_, bootstrap) = try await read(url)
            let initial = try Self.registry(ip, bootstrap: bootstrap)
            let (response, data, registry, endpoint) = try await readRegistration(ip, initial: initial)
            let value = try Self.registration(ip, registry: registry, data: data)
            return IPEvidence(source: source, ip: ip, state: .obtained, value: .registration(value),
                reason: (registry != initial ? L10n.text("经一次受控官方 RIR 转介。") : "") + L10n.text("登记资料不代表实际地理位置、住宅身份或滥用历史。"), sourceTime: value.changedAt,
                cache: response.age.flatMap { $0 >= 0 ? L10n.format("来源缓存 Age：%@ 秒", String($0)) : nil } ?? L10n.text("来源未说明缓存年龄"), endpoint: endpoint)
        }
        var parts = URLComponents(string: "https://stat.ripe.net/data/" + (source == .network ? "network-info" : "prefix-overview") + "/data.json")!
        if source == .prefix {
            guard let prefix, let range = IPPrefix(prefix), range.contains(ip.bytes) else { throw IPCheckError.mismatchedTarget }
        }
        parts.queryItems = [URLQueryItem(name: "resource", value: source == .network ? ip.address : prefix!)]
        let endpoint = parts.url!
        let (_, object) = try await read(endpoint)
        guard object["status"] as? String == "ok" else {
            if object["status"] as? String == "maintenance" { throw IPCheckError.unavailable }
            throw IPCheckError.invalidResponse
        }
        guard object["status_code"] as? Int == 200, let data = object["data"] as? [String: Any] else { throw IPCheckError.invalidResponse }
        let cached = Self.bool(object["cached"]).map { $0 ? L10n.text("使用来源缓存") : L10n.text("来源标为非缓存") } ?? L10n.text("来源缓存状态未知")
        let time = Self.text(data["query_time"]) ?? Self.text(object["data_last_updated"])
        if source == .network {
            if let resource = (object["query"] as? [String: Any])?["resource"] as? String,
                (try? PublicIP(resource)) != ip { throw IPCheckError.mismatchedTarget }
            let network = try Self.network(ip, data: data)
            return IPEvidence(source: source, ip: ip, state: network.prefix == nil || network.asns.isEmpty ? .insufficient : .obtained,
                value: .network(network), reason: L10n.text("RIS 采样可滞后；空结果不是安全或无滥用证明。"),
                sourceTime: time, cache: cached, endpoint: endpoint)
        }
        let value = try Self.overview(ip, expected: prefix!, data: data)
        return IPEvidence(source: source, ip: ip, state: value.origins.isEmpty ? .insufficient : .obtained,
            value: .prefix(value), reason: L10n.text("这里是 BGP 宣告机构，不等于地址登记持有者。"), sourceTime: time, cache: cached, endpoint: endpoint)
    }
    private func readRegistration(_ ip: PublicIP, initial: RDAPRegistry) async throws -> (IPHTTPResponse, [String: Any], RDAPRegistry, URL) {
        var registry = initial
        for hop in 0...1 {
            let endpoint = URL(string: registry.base + "ip/" + ip.address)!
            let response = try await transport.send(IPRequestPolicy.request(endpoint))
            try Task.checkCancellation()
            if (300...399).contains(response.status) {
                guard hop == 0, [301, 302, 303, 307, 308].contains(response.status),
                    let location = response.redirectLocation,
                    let destination = RDAPRegistry.allCases.first(where: { $0.admitted && $0 != registry && $0.base + "ip/" + ip.address == location })
                else { throw IPCheckError.redirect }
                registry = destination
                continue
            }
            try IPRequestPolicy.validate(response)
            guard let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw IPCheckError.invalidResponse }
            return (response, object, registry, endpoint)
        }
        throw IPCheckError.redirect
    }
    static func registry(_ ip: PublicIP, bootstrap: [String: Any]) throws -> RDAPRegistry {
        guard let services = bootstrap["services"] as? [[[String]]], services.count <= 2000 else { throw IPCheckError.invalidResponse }
        var matches: [(Int, [String])] = []
        for entry in services {
            guard entry.count == 2, entry[0].count <= 1000, entry[1].count <= 10 else { throw IPCheckError.invalidResponse }
            for cidr in entry[0] {
                guard let prefix = IPPrefix(cidr) else { throw IPCheckError.invalidResponse }
                if prefix.contains(ip.bytes) { matches.append((prefix.length, entry[1])) }
            }
        }
        guard let length = matches.map(\.0).max() else { throw IPCheckError.unapprovedRegistry }
        let chosen = matches.filter { $0.0 == length }.flatMap(\.1)
        let registries = RDAPRegistry.allCases.filter { chosen.contains($0.base) }
        guard registries.count == 1, registries[0].admitted else { throw IPCheckError.unapprovedRegistry }
        // Exact IANA-listed HTTPS base must also be in the fixed independent registry allowlist.
        return registries[0]
    }
    static func registration(_ ip: PublicIP, registry: RDAPRegistry, data: [String: Any]) throws -> IPRegistration {
        if let version = data["ipVersion"], version as? String != (ip.isIPv6 ? "v6" : "v4") { throw IPCheckError.mismatchedTarget }
        guard data["objectClassName"] as? String == "ip network",
            let startText = data["startAddress"] as? String, let start = IPBytes(startText),
            let endText = data["endAddress"] as? String, let end = IPBytes(endText),
            start.bytes.count == ip.bytes.count, end.bytes.count == ip.bytes.count,
            !ip.bytes.lexicographicallyPrecedes(start.bytes), !end.bytes.lexicographicallyPrecedes(ip.bytes) else { throw IPCheckError.mismatchedTarget }
        var registrant: String?
        // Only organisation registrants; never collect person/email/phone/address vCards or follow entity links.
        for entity in (data["entities"] as? [[String: Any]] ?? []).prefix(64) {
            guard (entity["roles"] as? [String] ?? []).contains("registrant"),
                let card = entity["vcardArray"] as? [Any], card.count == 2,
                let fields = card[1] as? [[Any]],
                fields.contains(where: { $0.count == 4 && $0[0] as? String == "kind" && $0[3] as? String == "org" }) else { continue }
            registrant = fields.first(where: { $0.count == 4 && $0[0] as? String == "fn" }).flatMap { text($0[3]) }
            if registrant != nil { break }
        }
        let country = text(data["country"]).flatMap { $0.utf8.count == 2 && $0.utf8.allSatisfy { (65...90).contains($0) } ? $0 : nil }
        let changed = (data["events"] as? [[String: Any]])?.first(where: { $0["eventAction"] as? String == "last changed" }).flatMap { text($0["eventDate"]) }
        return IPRegistration(registry: registry, networkName: text(data["name"]), registrant: registrant,
            country: country, start: start.text, end: end.text, changedAt: changed)
    }
    static func network(_ ip: PublicIP, data: [String: Any]) throws -> IPNetwork {
        for field in ["ip", "resource"] {
            if let value = data[field] {
                guard let text = value as? String, (try? PublicIP(text)) == ip else { throw IPCheckError.mismatchedTarget }
            }
        }
        var prefix: String?
        if let value = data["prefix"], !(value is NSNull) {
            guard let text = value as? String else { throw IPCheckError.invalidResponse }
            if !text.isEmpty {
                guard let cidr = IPPrefix(text), cidr.contains(ip.bytes),
                    (try? PublicIP(String(text.split(separator: "/")[0]))) != nil else { throw IPCheckError.mismatchedTarget }
                prefix = cidr.text
            }
        }
        let values = try asns(data["asns"])
        return IPNetwork(prefix: prefix, asns: values)
    }
    static func overview(_ ip: PublicIP, expected: String, data: [String: Any]) throws -> IPPrefixOverview {
        guard let resource = data["resource"] as? String, let prefix = IPPrefix(resource),
            prefix.text == expected, prefix.contains(ip.bytes) else { throw IPCheckError.mismatchedTarget }
        let values: [[String: Any]]
        if data["asns"] == nil || data["asns"] is NSNull { values = [] }
        else { guard let list = data["asns"] as? [[String: Any]], list.count <= 64 else { throw IPCheckError.invalidResponse }; values = list }
        var origins: [IPOrigin] = []
        for row in values {
            guard let value = asn(row["asn"]) else { throw IPCheckError.invalidResponse }
            guard !origins.contains(where: { $0.asn == value }) else { throw IPCheckError.invalidResponse }
            origins.append(IPOrigin(asn: value, holder: text(row["holder"])))
        }
        return IPPrefixOverview(prefix: prefix.text, announced: Self.bool(data["announced"]), origins: origins)
    }
    private static func asns(_ value: Any?) throws -> [UInt32] {
        if value == nil || value is NSNull { return [] }
        guard let values = value as? [Any], values.count <= 64 else { throw IPCheckError.invalidResponse }
        let parsed = values.compactMap(asn)
        guard parsed.count == values.count, Set(parsed).count == parsed.count else { throw IPCheckError.invalidResponse }
        return parsed.sorted()
    }
    private static func asn(_ value: Any?) -> UInt32? {
        if let text = value as? String, text.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt32(text), number > 0 { return number }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue >= 1,
            n.doubleValue <= Double(UInt32.max), n.doubleValue.rounded() == n.doubleValue { return n.uint32Value }
        return nil
    }
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let cleaned = String(String.UnicodeScalarView(string.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(200))
    }
}

public enum IPRiskProvider: String, CaseIterable, Identifiable, Sendable {
    case abuse = "AbuseIPDB", scamalytics = "Scamalytics", ipinfo = "IPinfo", ipqs = "IPQualityScore", spamhaus = "Spamhaus"
    public var id: String { rawValue }
    public var website: URL {
        let address = switch self {
        case .abuse: "https://www.abuseipdb.com/"
        case .scamalytics: "https://scamalytics.com/"
        case .ipinfo: "https://ipinfo.io/"
        case .ipqs: "https://www.ipqualityscore.com/"
        case .spamhaus: "https://check.spamhaus.org/"
        }
        return URL(string: address)!
    }
    public var reason: String {
        switch self {
        case .abuse: L10n.text("Check 查询与 Report 上报不同；本 App 不上报 IP。官方不建议客户端持有 API Key，V1 不直连。")
        case .scamalytics: L10n.text("免费 API 也需申请账户。数据随套餐变化；当前未接入 API，不读取付费占位字段。")
        case .ipinfo: L10n.text("ASN、数据中心、隐私及住宅代理字段随套餐变化。当前没有已授权的数据权限。")
        case .ipqs: L10n.text("需要账户和密钥；服务端密钥与客户端架构未完成准入，V1 不直连。")
        case .spamhaus: L10n.text("官方查询有访问与用途限制。PBL 是邮件发送策略，不等于恶意记录；V1 不做 DNSBL 查询。")
        }
    }
}
