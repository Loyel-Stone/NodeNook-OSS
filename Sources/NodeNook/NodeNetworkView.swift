import NodeNookCore
import SwiftUI

struct NodeNetworkView: View {
    @Environment(\.locale) private var locale
    @Bindable var store: NodeStore
    let server: NodeConfiguration
    @ViewState private var area = "服务器网络"
    @ViewState private var serviceURL = ""
    @ViewState private var authorized = false
    private var inventory: ServerNetworkInventory? { store.networkInventories[server.id] }
    var body: some View {
        let _ = locale
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker(L10n.text("网络功能"), selection: $area) {
                    Text(L10n.text("服务器网络")).tag("服务器网络")
                    Text(L10n.text("IP 资料")).tag("IP 资料")
                    Text(L10n.text("服务诊断")).tag("服务诊断")
                }.pickerStyle(.menu).labelsHidden().fixedSize()
                Spacer(minLength: 12)
                if area == "服务器网络" {
                    Button { Task { await store.inspectNetwork(server) } } label: {
                        Label(L10n.text("读取服务器网络"), systemImage: "arrow.clockwise")
                    }.disabled(store.busy)
                }
            }.controlSize(.small)
            if area == "IP 资料" {
                if let directory = store.dataDirectory {
                    NetworkIPView(initialAddress: server.host, directory: directory.appendingPathComponent("network", isDirectory: true))
                } else { Text(L10n.text("未提供公开版缓存目录，暂不启用 IP 查询。")) }
            } else if area == "服务器网络" {
                Text(L10n.text("从所选服务器通过 SSH 只读获取，不更改网络、客户端或访问权限。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if let status = store.networkStatus[server.id] { Text(L10n.text(status)) }
                    Spacer(minLength: 0)
                    if let inventory { Text(L10n.format("服务器采样时间：%@", inventory.capturedAt)).multilineTextAlignment(.trailing) }
                }.font(.system(size: 10)).foregroundStyle(.secondary)
                if let inventory { inventoryView(inventory) }
                else { ContentUnavailableView(L10n.text("尚无服务器网络信息"), systemImage: "network", description: Text(L10n.text("点击读取，查看接口、IPv4/IPv6 路由、监听服务和只读客户端状态。"))) }
            } else { serviceDiagnostics }
        }.font(.system(size: 13))
    }
    private func inventoryView(_ value: ServerNetworkInventory) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !value.warnings.isEmpty {
                Label(L10n.text("部分信息无法读取，空列表不代表不存在。"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                DisclosureGroup(L10n.text("读取限制")) {
                    ForEach(Array(value.warnings.enumerated()), id: \.offset) { _, warning in Text(warning).font(.system(size: 11)) }
                }
            }
            NookColumns {
                VStack(alignment: .leading, spacing: 16) {
                    interfaceSection(value)
                    Divider()
                    listenerSection(value)
                }
            } trailing: {
                VStack(alignment: .leading, spacing: 16) {
                    routeSection(value)
                    Divider()
                    warpSection(value)
                }
            }
            Divider()
            DisclosureGroup(L10n.text("当前 SSH 身份与访问事实")) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(L10n.text("账户"), value: value.access.currentUser + " · UID " + String(value.access.uid))
                    LabeledContent(L10n.text("用户组"), value: value.access.groups.joined(separator: "、"))
                    Text(accessState(value.access.authorizedKeysState)).foregroundStyle(.secondary)
                    ForEach(Array(value.access.keyFingerprints.enumerated()), id: \.offset) { _, fingerprint in
                        Text(fingerprint).font(.system(size: 11, design: .monospaced))
                    }
                    DisclosureGroup(L10n.text("读取范围")) {
                        Text(value.access.authorizedKeysState).font(.system(size: 11, design: .monospaced))
                        Text(L10n.text("仅检查当前用户默认授权文件的公钥指纹；未读取私钥、其他用户文件或密钥注释。文件中的指纹不等于完整有效权限，仍受 SSH/PAM/外部授权规则影响。"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.padding(.top, 8).textSelection(.enabled)
            }
        }
    }
    private func interfaceSection(_ value: ServerNetworkInventory) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("网络接口与地址"))
                if value.interfaces.isEmpty { Text(L10n.text("未获得接口信息。")).foregroundStyle(.secondary) }
                ForEach(Array(value.interfaces.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(item.name).fontWeight(.medium)
                            Spacer()
                            Text(L10n.text(item.state)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Text(item.addresses.isEmpty ? L10n.text("未报告地址") : item.addresses.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
        }
    }
    private func routeSection(_ value: ServerNetworkInventory) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("IPv4 / IPv6 路由与默认出口"))
                Text(L10n.text("主路由表；未检查策略路由或实际公网出口。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if value.routes.isEmpty { Text(L10n.text("未获得路由信息。")).foregroundStyle(.secondary) }
                ForEach(Array(value.routes.enumerated()), id: \.offset) { index, route in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(route.family + " · " + route.destination + (route.isDefault ? L10n.text(" · 默认路由") : ""))
                            .fontWeight(route.isDefault ? .medium : .regular)
                        Text(L10n.format("网关：%@ · 接口：%@ · 源地址：%@", route.gateway ?? L10n.text("未报告"), route.device ?? L10n.text("未知"), route.preferredSource ?? L10n.text("未报告")))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }.textSelection(.enabled)
        }
    }
    private func listenerSection(_ value: ServerNetworkInventory) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("本地监听服务"))
                if value.listeners.isEmpty { Text(L10n.text("未获得监听端口信息。")).foregroundStyle(.secondary) }
                ForEach(Array(value.listeners.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.transport + " · " + item.localAddress).font(.system(size: 12, design: .monospaced))
                        Text(item.process ?? L10n.text("进程未知／权限不足")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Text(L10n.text("仅列出当前服务器的监听端口，不扫描其他主机。进程信息可能受读取权限限制。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }.textSelection(.enabled)
        }
    }
    private func warpSection(_ value: ServerNetworkInventory) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 9) {
                SectionHeading(title: L10n.text("官方 WARP 客户端 · 只读"))
                LabeledContent(L10n.text("安装证据"), value: warpInstallation(value.warp.installation))
                LabeledContent(L10n.text("版本"), value: value.warp.version ?? L10n.text("未知"))
                LabeledContent(L10n.text("客户端报告"), value: warpConnection(value.warp.clientState))
                Divider()
                Text(L10n.text("实际流量是否经过客户端")).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(L10n.text("未知，不能由进程或连接状态推定"))
                DisclosureGroup(L10n.text("服务与状态证据")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(value.warp.serviceState).font(.system(size: 11, design: .monospaced))
                        if let output = value.warp.clientOutput { Text(output).font(.system(size: 11)) }
                        Text(L10n.text("不区分已注册消费者或组织角色，不接受条款、安装、注册、提取身份或更改连接与路由。"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }.padding(.top, 6)
                }.font(.system(size: 11))
            }.textSelection(.enabled)
        }
    }
    private var serviceDiagnostics: some View {
        VStack(alignment: .leading, spacing: 14) {
            NookSection {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: L10n.text("单个 HTTP / HTTPS 服务诊断"))
                    TextField(L10n.text("服务地址，例如 https://service.example.com/"), text: $serviceURL)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 360).accessibilityIdentifier("network.service.url")
                    Toggle(L10n.text("我拥有或获准诊断这个服务"), isOn: $authorized)
                    VStack(alignment: .leading, spacing: 8) {
                        DisclosureGroup(L10n.text("查询范围")) {
                            Text(L10n.text("从所选服务器执行 DNS、一次选定地址的 TCP、TLS 与 HTTP HEAD 请求。不跟随重定向，不读取响应正文，不批量扫描；地址不得含账号、查询参数或片段。"))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }.font(.system(size: 11))
                        Button(L10n.text("从服务器诊断服务")) {
                            do {
                                let target = try NetworkDiagnosticTarget(url: serviceURL, authorized: authorized)
                                Task { await store.diagnoseService(server, target: target) }
                            } catch { store.notice = error.localizedDescription }
                        }.buttonStyle(.borderedProminent).disabled(store.busy || !authorized || serviceURL.isEmpty)
                    }
                }
            }
            if let status = store.networkStatus[server.id], status != "服务器网络清单已更新。" { Text(L10n.text(status)).font(.system(size: 11)).foregroundStyle(.secondary) }
            if let result = store.serviceDiagnostics[server.id] {
                Divider()
                NookColumns {
                    diagnosticStages(result)
                } trailing: {
                    certificateSection(result)
                }
                Text(L10n.text("各阶段分别计时。Mac 到服务器的 SSH 或 ICMP 延迟另计。当前选定地址失败时，其他 IPv4/IPv6 地址的可达性仍未知。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.onChange(of: serviceURL) { _, _ in authorized = false }
    }
    private func diagnosticStages(_ result: ServiceDiagnosticResult) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("服务器侧诊断结果"))
                Text(result.targetURL).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                stage(L10n.text("DNS 解析"), result.dns)
                Divider()
                stage(L10n.text("TCP 建连"), result.tcp)
                Divider()
                stage(L10n.text("TLS 握手与验证"), result.tls)
                Divider()
                stage(L10n.text("HTTP HEAD 响应"), result.http)
                if let code = result.httpStatus { LabeledContent(L10n.text("HTTP 状态码"), value: String(code)) }
                LabeledContent(L10n.text("本次总耗时"), value: milliseconds(result.totalMilliseconds))
            }.textSelection(.enabled)
        }
    }
    private func certificateSection(_ result: ServiceDiagnosticResult) -> some View {
        NookSection {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: L10n.text("HTTPS 证书"))
                if let cert = result.certificate {
                    LabeledContent(L10n.text("主体"), value: cert.subject)
                    LabeledContent(L10n.text("签发者"), value: cert.issuer)
                    LabeledContent(L10n.text("生效时间"), value: cert.notBefore ?? L10n.text("未知"))
                    LabeledContent(L10n.text("到期时间"), value: cert.notAfter ?? L10n.text("未知"))
                    LabeledContent(L10n.text("剩余天数"), value: cert.daysRemaining.map(String.init) ?? L10n.text("未知"))
                    LabeledContent(L10n.text("系统信任与域名验证"), value: cert.hostnameVerified.map { $0 ? L10n.text("通过") : L10n.text("未通过") } ?? L10n.text("未知"))
                } else if result.tls.state != "notApplicable" {
                    Text(L10n.text("证书详情未知：TLS 验证未通过或尚未取得证书；不会绕过验证重试。"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else { Text(L10n.text("不适用")).foregroundStyle(.secondary) }
                Divider()
                LabeledContent(L10n.text("解析地址"), value: result.resolvedAddresses.joined(separator: "、"))
                LabeledContent(L10n.text("本次选定地址"), value: result.connectedAddress ?? L10n.text("未建立连接"))
            }.textSelection(.enabled)
        }
    }
    private func stage(_ title: String, _ value: DiagnosticStage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(stageName(value.state)).font(.system(size: 11))
                if let elapsed = value.milliseconds { Text(milliseconds(elapsed)).font(.system(size: 11)).monospacedDigit() }
            }
            DisclosureGroup(L10n.text("技术详情（服务器原文）")) {
                Text(value.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
    private func stageName(_ value: String) -> String {
        switch value {
        case "passed": L10n.text("通过")
        case "failed": L10n.text("失败")
        case "notRun": L10n.text("未运行")
        case "notApplicable": L10n.text("不适用")
        default: L10n.text("未知")
        }
    }
    private func accessState(_ value: String) -> String {
        switch value {
        case "observed fingerprints from current user default authorized_keys only; other authorization sources unknown":
            L10n.text("已读取默认授权文件的公钥指纹；其他授权来源未知。")
        case "default authorized_keys not observed; effective authorization unknown":
            L10n.text("未发现默认授权文件；实际访问权限未知。")
        default:
            L10n.text("默认授权文件无法确认；实际访问权限未知。")
        }
    }
    private func milliseconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) + " ms" }
    private func warpInstallation(_ value: String) -> String {
        switch value {
        case "cliAvailable": L10n.text("发现客户端 CLI，产品角色未核实")
        case "packageInstalled": L10n.text("软件包报告已安装")
        case "serviceObserved": L10n.text("发现服务配置，完整安装状态未知")
        default: L10n.text("信息不足，无法确认安装状态")
        }
    }
    private func warpConnection(_ value: String) -> String {
        switch value {
        case "connected": L10n.text("客户端报告已连接")
        case "disconnected": L10n.text("客户端报告未连接")
        case "connecting": L10n.text("客户端报告正在连接")
        case "disconnecting": L10n.text("客户端报告正在断开")
        default: L10n.text("未知／状态不可读取")
        }
    }
}
