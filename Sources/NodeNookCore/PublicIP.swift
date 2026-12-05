import Darwin
import Foundation

/// Literal parsing only. No DNS, URL interpretation, or network activity.
public struct PublicIP: Equatable, Hashable, Sendable {
    public let address: String
    let bytes: [UInt8]
    public var isIPv6: Bool { bytes.count == 16 }
    public init(_ input: String) throws {
        guard input.utf8.count <= 128 else { throw IPCheckError.invalidIP }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = IPBytes(value), Self.queryable(parsed) else { throw IPCheckError.invalidIP }
        address = parsed.text
        bytes = parsed.bytes
    }
    // Conservative V1: exclude *all* IANA special-purpose assignments, including
    // globally reachable protocol/anycast exceptions, plus multicast/reserved.
    // Registry review: 2026-10-23; IPv6 supports ordinary 2000::/3 unicast only.
    private static func queryable(_ ip: IPBytes) -> Bool {
        let denied = ip.bytes.count == 4 ? [
            "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
            "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
            "192.31.196.0/24", "192.52.193.0/24", "192.88.99.0/24", "192.168.0.0/16",
            "192.175.48.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
            "224.0.0.0/4", "240.0.0.0/4"
        ] : ["2001::/23", "2001:db8::/32", "2002::/16", "2620:4f:8000::/48", "3fff::/20"]
        if ip.bytes.count == 16, ip.bytes[0] & 0xe0 != 0x20 { return false }
        return !denied.contains { IPPrefix($0)?.contains(ip.bytes) == true }
    }
}

struct IPBytes: Equatable, Sendable {
    let bytes: [UInt8]
    let text: String
    init?(_ value: String) {
        guard !value.isEmpty, value.utf8.count < Int(INET6_ADDRSTRLEN),
            value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 46 || $0 == 58 }) else { return nil }
        var v4 = in_addr(), v6 = in6_addr()
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if inet_pton(AF_INET, value, &v4) == 1 {
            guard inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            bytes = withUnsafeBytes(of: v4) { Array($0) }
        } else if inet_pton(AF_INET6, value, &v6) == 1 {
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            bytes = withUnsafeBytes(of: v6) { Array($0) }
        } else { return nil }
        text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

struct IPPrefix: Equatable, Sendable {
    let bytes: [UInt8]
    let length: Int
    let text: String
    init?(_ value: String) {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let ip = IPBytes(String(parts[0])), let n = Int(parts[1]),
            String(n) == parts[1], (0...ip.bytes.count * 8).contains(n) else { return nil }
        var masked = ip.bytes
        for i in masked.indices {
            let bits = min(8, max(0, n - i * 8))
            masked[i] &= bits == 0 ? 0 : UInt8(255 << (8 - bits) & 255)
        }
        guard masked == ip.bytes else { return nil }
        bytes = masked; length = n; text = ip.text + "/" + String(n)
    }
    func contains(_ ip: [UInt8]) -> Bool {
        guard ip.count == bytes.count else { return false }
        for i in bytes.indices {
            let bits = min(8, max(0, length - i * 8))
            let mask: UInt8 = bits == 0 ? 0 : UInt8(255 << (8 - bits) & 255)
            if ip[i] & mask != bytes[i] { return false }
        }
        return true
    }
}

public enum IPCheckError: Error, Equatable, Sendable, LocalizedError {
    case invalidIP, invalidResponse, mismatchedTarget, redirect, oversized, network, timeout
    case authorization, payment, rateLimited(Int), unavailable, unapprovedRegistry
    public var errorDescription: String? {
        switch self {
        case .invalidIP: L10n.text("请输入普通公网 IPv4 或 IPv6 地址；不支持域名、URL、内网或特殊用途地址。")
        case .invalidResponse: L10n.text("服务返回的数据格式无法核验，请稍后重试或查看官方来源。")
        case .mismatchedTarget: L10n.text("返回的地址或范围与本次查询不一致，未采信结果。")
        case .redirect: L10n.text("服务要求跳转，已安全停止；不会跟随到其他地址。")
        case .oversized: L10n.text("服务响应超过安全大小限制，已停止读取。")
        case .network: L10n.text("网络中断或安全连接失败，请检查本机网络。")
        case .timeout: L10n.text("查询超时，可稍后主动重试。")
        case .authorization: L10n.text("服务要求授权，或当前访问未获允许。")
        case .payment: L10n.text("当前服务或字段需要付费权限。")
        case .rateLimited(let seconds): L10n.format("服务限制了查询频率，请至少等待 %@ 秒后再试。", String(seconds))
        case .unavailable: L10n.text("服务暂时不可用，没有据此判断 IP 风险。")
        case .unapprovedRegistry: L10n.text("该注册机构端点尚未通过本版本准入，不会自动跟随或改用其他服务。")
        }
    }
}
