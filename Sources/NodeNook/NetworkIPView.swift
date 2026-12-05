import Foundation
import NodeNookCore
import SwiftUI

/// Public network registration and routing evidence.
@MainActor struct NetworkIPView: View {
    @Environment(\.locale) private var locale
    let initialAddress: String
    @ViewState private var store: IPCheckStore
    init(initialAddress: String, directory: URL) {
        self.initialAddress = initialAddress
        _store = ViewState(initialValue: IPCheckStore(drop: DropCheckStore(
            provider: DropRepository(directory: directory.appendingPathComponent("drop-cache", isDirectory: true)))))
    }
    var body: some View {
        let _ = locale
        return TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 16) {
                NookSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("IP 注册与路由")).font(.headline)
                        TextField(L10n.text("公网 IPv4 或 IPv6 地址"), text: Binding(get: { store.input }, set: { store.changeInput($0) }))
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 320).accessibilityIdentifier("network.ip.input")
                        if let ip = store.normalized {
                            LabeledContent(L10n.text("地址类型"), value: ip.isIPv6 ? "IPv6" : "IPv4")
                        } else if !store.input.isEmpty {
                            Text(L10n.text("请输入普通公网 IP，不查询内网、特殊用途地址或域名。")).font(.callout).foregroundStyle(.secondary)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                sourceOptions
                            }
                            VStack(alignment: .leading, spacing: 8) { sourceOptions }
                        }
                        Text(L10n.text("按需从这台 Mac 向 IANA／官方 RIR、RIPEstat 查询所填公网地址；这些信息不证明服务器的实际出口。"))
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button(L10n.text("查询所选来源")) {
                                if let intent = try? store.prepare() { store.begin(intent, authorized: true) }
                            }.buttonStyle(.borderedProminent).disabled(!store.canQuery).accessibilityIdentifier("network.ip.query")
                            if store.busy {
                                ProgressView().controlSize(.small)
                                Button(L10n.text("取消")) { store.cancel() }
                            } else { Button(L10n.text("清除结果")) { store.clear() } }
                            if store.remainingWait > 0 { Text(L10n.format("重新查询等待：%d 秒", store.remainingWait)).font(.caption).foregroundStyle(.secondary) }
                        }
                        if let notice = store.notice { Text(L10n.text(notice)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Divider()
                if store.expired { Label(L10n.text("查询结果已过期，请主动重新查询。"), systemImage: "clock.badge.exclamationmark").foregroundStyle(.secondary) }
                ForEach(store.currentEvidence, id: \.source) { evidence in evidenceCard(evidence) }
                if store.originConflict {
                    Label(L10n.text("两次采样的起源 ASN 不一致，保留各自结果，暂不合并为确定结论。"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !store.currentEvidence.isEmpty { Divider() }
                dropSection
                DisclosureGroup(L10n.text("来源、缓存与未知属性")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.text("登记国家不等于实际位置；登记机构与 BGP 宣告机构可能不同。住宅、移动、机房性质及完整滥用历史均为未知。"))
                        Text(L10n.text("注册和路由结果只保留在当前会话内存，五分钟失效；不保存查询历史。DROP 官方名单单独保存本机缓存，至少间隔二十四小时更新。查询服务可看到请求来源地址。"))
                        Link(L10n.text("IANA RDAP 引导说明"), destination: URL(string: "https://www.iana.org/assignments/rdap-ipv4/")!)
                        Link(L10n.text("RIPEstat 使用条款"), destination: URL(string: "https://www.ripe.net/about-us/legal/ripestat-service-terms-and-conditions/")!)
                        Link(L10n.text("Spamhaus DROP 合理使用政策"), destination: URL(string: "https://www.spamhaus.org/blocklists/drop-fair-use-policy/")!)
                    }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .onAppear { store.open(host: initialAddress) }
        .onDisappear { store.close() }
    }
    @ViewBuilder private var sourceOptions: some View {
        Toggle(L10n.text("RDAP 注册信息"), isOn: Binding(get: { store.registrationSelected }, set: { store.select(registration: $0, routing: store.routingSelected) }))
        Toggle(L10n.text("ASN 与路由宣告"), isOn: Binding(get: { store.routingSelected }, set: { store.select(registration: store.registrationSelected, routing: $0) }))
    }
    private func evidenceCard(_ row: IPEvidence) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(L10n.text(row.source.title)).font(.headline); Spacer(); Text(L10n.text(row.state.rawValue)).font(.caption).foregroundStyle(.secondary) }
                switch row.value {
                case .registration(let value):
                    LabeledContent(L10n.text("注册机构"), value: value.registry.rawValue)
                    LabeledContent(L10n.text("登记网络名"), value: value.networkName ?? L10n.text("未知"))
                    LabeledContent(L10n.text("登记持有者"), value: value.registrant ?? L10n.text("未知"))
                    LabeledContent(L10n.text("登记国家／地区（非定位）"), value: value.country ?? L10n.text("未知"))
                    LabeledContent(L10n.text("登记范围"), value: value.start + " — " + value.end)
                    if let terms = registrationTerms(value.registry) { Link(L10n.text("注册来源说明与条款"), destination: terms).font(.caption) }
                case .network(let value):
                    LabeledContent(L10n.text("路由前缀"), value: value.prefix ?? L10n.text("未知"))
                    LabeledContent(L10n.text("起源 ASN"), value: value.asns.isEmpty ? L10n.text("未知") : value.asns.map { "AS" + String($0) }.joined(separator: "、"))
                case .prefix(let value):
                    LabeledContent(L10n.text("采样前缀"), value: value.prefix)
                    LabeledContent(L10n.text("BGP 宣告"), value: value.announced.map { $0 ? L10n.text("采样中有宣告") : L10n.text("采样中未见宣告") } ?? L10n.text("未知"))
                    if value.origins.isEmpty { LabeledContent(L10n.text("宣告机构"), value: L10n.text("未知")) }
                    ForEach(value.origins, id: \.asn) { origin in LabeledContent("AS" + String(origin.asn), value: origin.holder ?? L10n.text("机构名未知")) }
                case nil: EmptyView()
                }
                Text(L10n.text(row.reason)).font(.callout).foregroundStyle(.secondary)
                DisclosureGroup(L10n.text("数据时间与来源")) {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(L10n.text("本次获取"), value: row.retrievedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage))))
                        LabeledContent(L10n.text("来源数据时间"), value: row.sourceTime ?? L10n.text("来源未提供"))
                        Text(L10n.text(row.cache))
                        if let endpoint = row.endpoint { Link(endpoint.absoluteString, destination: endpoint).lineLimit(3) }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.textSelection(.enabled)
        }
    }
    private func registrationTerms(_ registry: RDAPRegistry) -> URL? {
        switch registry {
        case .arin: URL(string: "https://www.arin.net/resources/registry/whois/tou/")
        case .ripe: URL(string: "https://docs.db.ripe.net/HTML-Terms-And-Conditions/")
        case .apnic: URL(string: "https://www.apnic.net/about-apnic/whois_search/about/rdap/")
        case .afrinic: URL(string: "https://www.afrinic.net/whois-terms.html")
        case .lacnic: nil // Existing provider admission remains closed.
        }
    }
    private var dropSection: some View {
        NookSection {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text(L10n.text("Spamhaus DROP 网段核对")).font(.headline); Spacer(); Text(L10n.text(store.drop.title)).font(.caption).foregroundStyle(.secondary) }
                Text(L10n.text(store.drop.explanation)).font(.callout).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Button(L10n.text("使用本机名单核对")) { if let ip = store.normalized { store.drop.check(ip) } }
                        .disabled(store.normalized == nil || store.drop.busy)
                    Button(L10n.text("下载／更新所选地址族名单")) { if let ip = store.normalized { store.drop.update(ip, authorized: true) } }
                        .disabled(store.normalized == nil || !store.drop.canUpdate)
                    if store.drop.busy { ProgressView().controlSize(.small); Button(L10n.text("取消")) { store.drop.cancel() } }
                }
                Text(L10n.text("下载只请求官方 IPv4／IPv6 网段名单，不发送待核对 IP。未命中不代表绝对安全或无滥用历史。"))
                    .font(.caption).foregroundStyle(.secondary)
                if let snapshot = store.drop.snapshot {
                    DisclosureGroup(L10n.text("名单来源与核对详情")) {
                        VStack(alignment: .leading, spacing: 6) {
                            Link("The Spamhaus Project · " + snapshot.family.title, destination: snapshot.family.source)
                            if let list = snapshot.list {
                                Text(list.copyright)
                                LabeledContent(L10n.text("生成时间"), value: list.generatedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage))))
                                LabeledContent(L10n.text("名单有效至"), value: list.expiresAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage))))
                                LabeledContent(L10n.text("网段记录数"), value: String(list.entries.count))
                                Link(L10n.text("数据使用条款"), destination: URL(string: list.terms)!)
                            }
                            if let fetched = snapshot.downloadedAt { LabeledContent(L10n.text("下载时间"), value: fetched.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage)))) }
                            if let next = snapshot.nextUpdate { LabeledContent(L10n.text("下次可更新"), value: next.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage)))) }
                            if let result = store.drop.currentResult {
                                LabeledContent(L10n.text("本地核对时间"), value: result.checkedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: L10n.resolvedLanguage))))
                                ForEach(Array(result.matches.prefix(20).enumerated()), id: \.offset) { _, entry in Text(entry.cidr + " · " + entry.sblID + " · " + entry.registry) }
                                if result.matches.count > 20 { Text(L10n.text("此处仅显示前二十条匹配记录。")) }
                            }
                        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } else { Text(L10n.text("来源：The Spamhaus Project。没有名单时不作命中判断。")).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
