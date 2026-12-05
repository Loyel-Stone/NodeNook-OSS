import Foundation
import Observation

public struct DropResult: Sendable {
    public let ip: PublicIP
    public let checkedAt: Date
    public let matches: [DropEntry]
}

/// Match results are memory-only. The shared repository receives an address family, never the target IP.
@Observable @MainActor public final class DropCheckStore {
    public private(set) var busy = false
    public private(set) var downloading = false
    public private(set) var snapshot: DropSnapshot?
    public private(set) var result: DropResult?
    public private(set) var error: String?
    private let provider: any DropProviding
    private let now: @MainActor () -> Date
    private var active = false
    private var generation = UUID()
    private var task: Task<Void, Never>?
    public init(provider: any DropProviding = DropRepository.shared, now: @escaping @MainActor () -> Date = Date.init) {
        self.provider = provider; self.now = now
    }
    public var canUpdate: Bool { active && !busy && (snapshot?.nextUpdate.map { now() >= $0 } ?? true) }
    public var currentResult: DropResult? {
        guard active, !busy, error == nil, snapshot?.interrupted == false, let list = snapshot?.list,
            list.fresh(at: now()), let result, now().timeIntervalSince(result.checkedAt) >= 0,
            now().timeIntervalSince(result.checkedAt) < 300 else { return nil }
        return result
    }
    public var title: String {
        if busy { return downloading ? L10n.text("正在更新名单") : L10n.text("正在本地核对") }
        if error != nil || snapshot?.interrupted == true { return L10n.text("名单不可用") }
        guard let snapshot else { return L10n.text("尚无检测依据") }
        guard let list = snapshot.list else { return L10n.text("尚未下载") }
        if !list.fresh(at: now()) { return L10n.text("名单已过期") }
        guard let currentResult else { return result == nil ? L10n.text("尚未核对") : L10n.text("核对结果已过期") }
        return currentResult.matches.isEmpty ? L10n.text("未命中当前名单") : L10n.text("命中 Spamhaus DROP")
    }
    public var explanation: String {
        if let error { return error }
        if snapshot?.interrupted == true { return DropError.interrupted.localizedDescription }
        if let currentResult {
            return currentResult.matches.isEmpty
                ? L10n.text("这份有效名单未包含该 IP，不代表纯净、无恶意历史或住宅属性。")
                : L10n.text("该 IP 属于 Spamhaus 列出的高风险网络段，不等于已证明它亲自实施攻击。")
        }
        if let list = snapshot?.list, !list.fresh(at: now()) { return L10n.text("当前名单已失效，请在冷却结束后主动更新，不能沿用旧判断。") }
        if result != nil { return L10n.text("核对结果已过期，请重新进行本地核对；不会重新下载名单。") }
        return L10n.text("使用本机名单核对，不向 Spamhaus 发送待查 IP。首次使用需主动下载名单。")
    }
    public func open() { cancel(); active = true }
    @discardableResult public func check(_ ip: PublicIP) -> Task<Void, Never>? { perform(ip, update: false) }
    @discardableResult public func update(_ ip: PublicIP, authorized: Bool) -> Task<Void, Never>? {
        guard authorized else { return nil }
        return perform(ip, update: true)
    }
    private func perform(_ ip: PublicIP, update: Bool) -> Task<Void, Never>? {
        guard active, !busy else { return nil }
        cancel()
        busy = true; downloading = update
        let current = generation, family = DropFamily(ip), date = now()
        task = Task { [weak self, provider] in
            guard let self else { return }
            do {
                let value = try await (update ? provider.update(family, now: date) : provider.read(family, now: date))
                guard self.active, self.generation == current, !Task.isCancelled else { return }
                guard value.family == family, value.list.map({ $0.family == family }) ?? true else { throw DropError.format }
                self.snapshot = value
                if !value.interrupted, let list = value.list, list.fresh(at: self.now()) {
                    self.result = DropResult(ip: ip, checkedAt: self.now(), matches: list.matches(ip))
                }
            } catch {
                guard self.active, self.generation == current, !Task.isCancelled else { return }
                // Reload the durable reservation to show the true next eligible update, even after failure.
                let value = try? await provider.read(family, now: self.now())
                guard self.active, self.generation == current, !Task.isCancelled else { return }
                self.snapshot = value?.family == family ? value : nil
                if let e = error as? DropError { self.error = e.localizedDescription }
                else if error is IPCheckError || error is URLError { self.error = IPCheckStore.safeError(error).localizedDescription }
                else { self.error = DropError.cache.localizedDescription }
            }
            guard self.generation == current, self.active else { return }
            self.busy = false; self.downloading = false; self.task = nil
        }
        return task
    }
    public func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        busy = false; downloading = false; snapshot = nil; result = nil; error = nil
    }
    public func close() { cancel(); active = false }
}
