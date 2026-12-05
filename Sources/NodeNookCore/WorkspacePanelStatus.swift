import Foundation

/// A deliberately narrow adapter for an existing 3X-UI panel with a Monitor token.
/// The user supplies the panel base URL; no discovery, session login or configuration API.
public struct WorkspacePanelStatus: Sendable {
    public let panelVersion: String?
    public let coreVersion: String?
    public let coreState: String?
    public let coreReportedError: Bool
    public let serverBytesSent: Int64?
    public let serverBytesReceived: Int64?

    struct Envelope: Decodable {
        let success: Bool
        let obj: Payload?
    }
    struct Payload: Decodable {
        struct Core: Decodable { let version: String?; let state: String?; let errorMsg: String? }
        struct Traffic: Decodable { let sent: Int64?; let recv: Int64? }
        let panelVersion: String?
        let xray: Core?
        let netTraffic: Traffic?
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 98_304 else { throw NodeNookError.responseTooLarge }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.success, let value = envelope.obj else { throw NodeNookError.invalidResponse }
        let panel = cleanedVersion(value.panelVersion)
        let core = cleanedVersion(value.xray?.version)
        let state = value.xray?.state.flatMap { ["running", "stop", "stopped", "error"].contains($0) ? $0 : nil }
        guard panel != nil || core != nil || state != nil else { throw NodeNookError.invalidResponse }
        return WorkspacePanelStatus(panelVersion: panel, coreVersion: core, coreState: state,
                                    coreReportedError: value.xray?.errorMsg?.isEmpty == false,
                                    serverBytesSent: value.netTraffic?.sent.flatMap { $0 >= 0 ? $0 : nil },
                                    serverBytesReceived: value.netTraffic?.recv.flatMap { $0 >= 0 ? $0 : nil })
    }

    private static func cleanedVersion(_ version: String?) -> String? {
        version.flatMap { $0.range(of: "^[A-Za-z0-9][A-Za-z0-9.+~_-]{0,63}$", options: .regularExpression) == nil ? nil : $0 }
    }

    static func statusRequest(panel: WorkspaceBookmark, token: String) throws -> URLRequest {
        guard panel.kind == .panel, let url = try? panel.panelURL(),
              url.scheme?.lowercased() == "https",
              token.range(of: "^[A-Za-z0-9._~-]{12,512}$", options: .regularExpression) != nil else {
            throw NodeNookError.configuration(L10n.text("请选择 HTTPS 面板并输入其 Monitor 令牌。"))
        }
        var request = URLRequest(url: url.appending(path: "panel/api/server/status"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpShouldHandleCookies = false
        return request
    }

    public static func read(panel: WorkspaceBookmark, token: String) async throws -> Self {
        let request = try statusRequest(panel: panel, token: token)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: RejectPanelRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (body, response) = try await session.bytes(for: request)
        } catch let error as URLError {
            try Task.checkCancellation()
            switch error.code {
            case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                    .serverCertificateNotYetValid, .secureConnectionFailed:
                throw NodeNookError.configuration(L10n.text("无法验证面板的 HTTPS 连接，请检查域名和证书。"))
            case .timedOut:
                throw NodeNookError.configuration(L10n.text("读取面板状态超时，请检查面板是否可访问。"))
            default: throw error
            }
        }
        try validateStatusResponse(response)
        var data = Data()
        for try await byte in body {
            guard data.count < 98_304 else { throw NodeNookError.responseTooLarge }
            data.append(byte)
        }
        return try decode(data)
    }
    static func validateStatusResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw NodeNookError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 300..<400: throw NodeNookError.redirectBlocked
        case 401, 403:
            throw NodeNookError.configuration(L10n.text("面板拒绝读取。请核对 Monitor 令牌和访问范围。"))
        case 404, 405:
            throw NodeNookError.configuration(L10n.text("此面板地址或版本未提供受支持的状态接口。"))
        case 429:
            throw NodeNookError.configuration(L10n.text("面板暂时限制请求，请稍后手动重试。"))
        default:
            throw NodeNookError.configuration(L10n.format("面板返回 HTTP %@。", String(http.statusCode)))
        }
        guard http.mimeType?.lowercased() == "application/json" else { throw NodeNookError.invalidResponse }
    }

}

private final class RejectPanelRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
