import Foundation

public enum RDAPRegistry: String, Sendable, CaseIterable {
    case arin = "ARIN", ripe = "RIPE NCC", apnic = "APNIC", lacnic = "LACNIC", afrinic = "AFRINIC"
    // LACNIC endpoint is known from IANA, but its current access terms were not
    // fully verified in P1-J. Fail closed until a separate admission review.
    var admitted: Bool { self != .lacnic }
    var base: String {
        switch self {
        case .arin: "https://rdap.arin.net/registry/"
        case .ripe: "https://rdap.db.ripe.net/"
        case .apnic: "https://rdap.apnic.net/"
        case .lacnic: "https://rdap.lacnic.net/rdap/"
        case .afrinic: "https://rdap.afrinic.net/rdap/"
        }
    }
}

public struct IPHTTPResponse: Sendable {
    public let data: Data
    public let status: Int
    public let contentType: String
    public let age: Int?
    public let retryAfter: String?
    public let redirectLocation: String?
    public init(data: Data, status: Int = 200, contentType: String = "application/json", age: Int? = nil, retryAfter: String? = nil, redirectLocation: String? = nil) {
        self.data = data; self.status = status; self.contentType = contentType
        self.age = age; self.retryAfter = retryAfter; self.redirectLocation = redirectLocation
    }
}

public protocol IPQueryTransport: Sendable {
    func send(_ request: URLRequest) async throws -> IPHTTPResponse
}

/// Separate from panel transport: never accepts monitor/admin credentials or arbitrary origins.
enum IPRequestPolicy {
    static let maximumBytes = 1_048_576
    static func allowed(_ request: URLRequest) -> Bool {
        guard request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
            let url = request.url, url.scheme == "https", url.port == nil || url.port == 443,
            url.user == nil, url.password == nil, url.fragment == nil,
            (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy({ ["accept", "user-agent"].contains($0.lowercased()) }) else { return false }
        if ["https://data.iana.org/rdap/ipv4.json", "https://data.iana.org/rdap/ipv6.json"].contains(url.absoluteString) { return true }
        if DropFamily.allCases.contains(where: { url == $0.source }) { return true }
        for registry in RDAPRegistry.allCases where registry.admitted {
            let base = registry.base + "ip/"
            if url.absoluteString.hasPrefix(base), url.query == nil,
                let ip = try? PublicIP(String(url.absoluteString.dropFirst(base.count))),
                url.absoluteString == base + ip.address { return true }
        }
        guard url.host == "stat.ripe.net", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let items = parts.queryItems, items.count == 1, items[0].name == "resource", let value = items[0].value else { return false }
        if url.path == "/data/network-info/data.json" { return (try? PublicIP(value))?.address == value }
        if url.path == "/data/prefix-overview/data.json", let prefix = IPPrefix(value), prefix.text == value {
            return (try? PublicIP(String(value.split(separator: "/")[0]))) != nil
        }
        return false
    }
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json, application/rdap+json", forHTTPHeaderField: "Accept")
        request.setValue("NodeNook/2.0 (IP lookup)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }
    static func retrySeconds(_ value: String?, now: Date = Date()) -> Int {
        if let value, let seconds = Int(value.trimmingCharacters(in: .whitespaces)), seconds >= 0 { return max(1, seconds) }
        if let value {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let date = f.date(from: value), date > now { return max(1, Int(date.timeIntervalSince(now).rounded(.up))) }
        }
        return 60
    }
    static func validate(_ response: IPHTTPResponse, allowDROP: Bool = false) throws {
        switch response.status {
        case 200: break
        case 300...399: throw IPCheckError.redirect
        case 401, 403: throw IPCheckError.authorization
        case 402: throw IPCheckError.payment
        case 429: throw IPCheckError.rateLimited(retrySeconds(response.retryAfter))
        case 404: throw IPCheckError.unavailable
        default: throw IPCheckError.unavailable
        }
        guard response.data.count <= maximumBytes else { throw IPCheckError.oversized }
        let type = response.contentType.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
        guard type == "application/json" || type == "application/rdap+json" || (allowDROP && type == "text/json") else { throw IPCheckError.invalidResponse }
    }
}

private final class IPNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// In-process only; no history. All window instances share host throttling and Retry-After.
actor IPQueryBudget {
    static let shared = IPQueryBudget()
    private var previous: [String: Date] = [:]
    private var blocked: [String: Date] = [:]
    private var inFlight: Set<String> = []
    func reserve(_ host: String) async throws {
        guard !inFlight.contains(host) else { throw IPCheckError.rateLimited(1) }
        let now = Date()
        if let until = blocked[host], until > now {
            throw IPCheckError.rateLimited(max(1, Int(until.timeIntervalSince(now).rounded(.up))))
        }
        let scheduled = max(now, previous[host]?.addingTimeInterval(1) ?? now)
        previous[host] = scheduled
        inFlight.insert(host)
        let delay = scheduled.timeIntervalSinceNow
        do {
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            try Task.checkCancellation()
            if let until = blocked[host], until > Date() {
                throw IPCheckError.rateLimited(max(1, Int(until.timeIntervalSinceNow.rounded(.up))))
            }
        } catch {
            inFlight.remove(host)
            throw error
        }
    }
    func release(_ host: String) { inFlight.remove(host) }
    func block(_ host: String, seconds: Int) {
        let until = seconds > 31_536_000 ? Date.distantFuture : Date().addingTimeInterval(TimeInterval(seconds))
        blocked[host] = max(blocked[host] ?? .distantPast, until)
    }
}

public final class IPHTTPSession: IPQueryTransport, Sendable {
    private let session: URLSession
    private let budget: IPQueryBudget
    public convenience init() { self.init(configuration: .ephemeral, budget: .shared) }
    init(configuration: URLSessionConfiguration, budget: IPQueryBudget) {
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10; configuration.timeoutIntervalForResource = 15
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: IPNoRedirect(), delegateQueue: nil)
        self.budget = budget
    }
    deinit { session.invalidateAndCancel() }
    public func send(_ request: URLRequest) async throws -> IPHTTPResponse {
        guard IPRequestPolicy.allowed(request), let host = request.url?.host else { throw IPCheckError.invalidIP }
        try await budget.reserve(host)
        do {
            let result = try await receive(request, host: host)
            await budget.release(host)
            return result
        } catch {
            await budget.release(host)
            throw error
        }
    }
    private func receive(_ request: URLRequest, host: String) async throws -> IPHTTPResponse {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() } // Also stop rejected, oversized and unread error bodies.
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw IPCheckError.invalidResponse }
        if http.statusCode == 429 {
            let value = IPRequestPolicy.retrySeconds(http.value(forHTTPHeaderField: "Retry-After"))
            await budget.block(host, seconds: value)
            throw IPCheckError.rateLimited(value)
        }
        if (300...399).contains(http.statusCode) {
            // Never follow here. Only the RDAP client can validate and reissue a
            // single exact-target GET to another independently approved RIR.
            return IPHTTPResponse(data: Data(), status: http.statusCode,
                redirectLocation: http.value(forHTTPHeaderField: "Location"))
        }
        guard http.expectedContentLength <= IPRequestPolicy.maximumBytes else { throw IPCheckError.oversized }
        // Error bodies are unnecessary and may contain reflected request data. Never read or log them.
        if http.statusCode != 200 { return IPHTTPResponse(data: Data(), status: http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < IPRequestPolicy.maximumBytes else { throw IPCheckError.oversized }
            data.append(byte)
        }
        return IPHTTPResponse(data: data, status: http.statusCode,
            contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "",
            age: http.value(forHTTPHeaderField: "Age").flatMap(Int.init))
    }
}
