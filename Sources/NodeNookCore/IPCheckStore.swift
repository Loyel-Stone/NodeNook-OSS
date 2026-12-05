import Foundation
import Observation

public struct IPNodeContext: Equatable, Sendable {
    public let id: UUID
    public let target: String
    public let name: String
    public init(id: UUID, target: String, name: String) { self.id = id; self.target = target; self.name = name }
}
public struct IPQueryIntent: Sendable {
    let revision: UUID
    public let ip: PublicIP
    public let registration: Bool
    public let routing: Bool
}

/// Query results are session-only; DROP's separate repository caches public feed bytes, never query history.
@Observable @MainActor public final class IPCheckStore {
    public private(set) var input = ""
    public private(set) var context: IPNodeContext?
    public private(set) var registrationSelected = true
    public private(set) var routingSelected = true
    public private(set) var busy = false
    public private(set) var evidence: [IPSource: IPEvidence] = [:]
    public private(set) var notice: String?
    public private(set) var startedAt: Date?
    private var revision = UUID()
    private var task: Task<Void, Never>?
    private var active = false
    private var lastAttempt: Date?
    private let client: any IPLookup
    private let now: @MainActor () -> Date
    public let drop: DropCheckStore
    public init(client: any IPLookup = IPDataClient(), now: @escaping @MainActor () -> Date = Date.init, drop: DropCheckStore? = nil) {
        self.client = client; self.now = now
        self.drop = drop ?? DropCheckStore(now: now)
    }
    public var normalized: PublicIP? { try? PublicIP(input) }
    public var remainingWait: Int { lastAttempt.map { max(0, Int((30 - now().timeIntervalSince($0)).rounded(.up))) } ?? 0 }
    public var canQuery: Bool { active && !busy && normalized != nil && (registrationSelected || routingSelected) && remainingWait == 0 }
    public var expired: Bool { startedAt.map { now().timeIntervalSince($0) >= 300 } == true }
    public var currentEvidence: [IPEvidence] {
        guard active, !expired, let ip = normalized else { return [] }
        return IPSource.allCases.compactMap { evidence[$0] }.filter { $0.ip == ip }
    }
    public var originConflict: Bool {
        guard case .network(let network) = currentEvidence.first(where: { $0.source == .network })?.value,
            case .prefix(let prefix) = currentEvidence.first(where: { $0.source == .prefix })?.value else { return false }
        return Set(network.asns) != Set(prefix.origins.map(\.asn))
    }
    public func open(host: String? = nil, context: IPNodeContext? = nil) {
        invalidate()
        self.context = context; active = true
        drop.open()
        input = host.flatMap { try? PublicIP($0) }?.address ?? ""
        notice = host != nil ? L10n.text("预填值来自服务器的管理地址，实际出口可能不同。只查询普通公网 IP，域名与内网地址不会自动发送。") : nil
    }
    public func changeInput(_ value: String) {
        guard value != input else { return }
        // Preserve what was entered; truncating could turn an invalid pasted
        // string into a different, valid IP. PublicIP applies the size limit.
        invalidate(); input = value
    }
    public func select(registration: Bool, routing: Bool) {
        guard registration != registrationSelected || routing != routingSelected else { return }
        invalidate(); registrationSelected = registration; routingSelected = routing
    }
    public func prepare() throws -> IPQueryIntent {
        guard active, !busy else { throw IPCheckError.unavailable }
        return IPQueryIntent(revision: revision, ip: try PublicIP(input), registration: registrationSelected, routing: routingSelected)
    }
    @discardableResult public func begin(_ intent: IPQueryIntent, authorized: Bool) -> Task<Void, Never>? {
        guard authorized, intent.revision == revision, intent.ip == normalized,
            intent.registration == registrationSelected, intent.routing == routingSelected, canQuery else { return nil }
        invalidate()
        let current = revision
        let ip = intent.ip
        input = ip.address; busy = true; startedAt = now(); lastAttempt = now()
        let sources: [IPSource] = (intent.registration ? [.registration] : []) + (intent.routing ? [.network, .prefix] : [])
        task = Task { [weak self, client] in
            guard let self else { return }
            var prefix: String?
            for source in sources {
                guard self.revision == current, !Task.isCancelled, self.active else { return }
                do {
                    if source == .prefix, prefix == nil {
                        self.evidence[source] = IPEvidence(source: source, ip: ip, state: .insufficient,
                            reason: L10n.text("尚无可核验的路由前缀，未向 Prefix Overview 发出请求。"), retrievedAt: self.now())
                        continue
                    }
                    let result = try await client.lookup(ip, source: source, prefix: prefix)
                    guard self.revision == current, !Task.isCancelled, self.active else { return }
                    guard result.ip == ip, result.source == source else { throw IPCheckError.mismatchedTarget }
                    self.evidence[source] = result
                    if case .network(let network) = result.value { prefix = network.prefix }
                } catch {
                    guard self.revision == current, !Task.isCancelled, self.active else { return }
                    let safe = Self.safeError(error)
                    let state: IPQueryState
                    switch safe {
                    case .authorization, .payment: state = .needsConfiguration
                    case .unavailable, .rateLimited, .unapprovedRegistry: state = .unavailable
                    default: state = .failed
                    }
                    self.evidence[source] = IPEvidence(source: source, ip: ip, state: state,
                        reason: safe.localizedDescription, retrievedAt: self.now())
                }
            }
            guard self.revision == current, !Task.isCancelled else { return }
            self.busy = false; self.task = nil
            self.notice = L10n.text("本次查询已结束；各来源独立判断，缺失或失败不代表无风险。")
        }
        return task
    }
    public func cancel() { invalidate(); notice = L10n.text("已取消查询，没有复用旧结果。") }
    public func clear() { invalidate(); notice = L10n.text("结果已清除，未保存查询历史。") }
    public func close() { invalidate(); drop.close(); active = false; input = ""; context = nil }
    private func invalidate() {
        revision = UUID(); task?.cancel(); task = nil; busy = false
        evidence = [:]; startedAt = nil; notice = nil
        drop.cancel()
    }
    public nonisolated static func safeError(_ error: Error) -> IPCheckError {
        if let error = error as? IPCheckError { return error }
        if let error = error as? URLError, error.code == .timedOut { return .timeout }
        return .network // Never show reflected response bodies, raw URLs, or underlying errors.
    }
}
