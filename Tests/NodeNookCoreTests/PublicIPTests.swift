import Foundation
import Testing
@testable import NodeNookCore

actor IPFixtureTransport: IPQueryTransport {
    var requests: [URLRequest] = []
    var responses: [IPHTTPResponse]
    init(_ responses: [IPHTTPResponse]) { self.responses = responses }
    func send(_ request: URLRequest) async throws -> IPHTTPResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }
}
func ipResponse(_ value: [String: Any], status: Int = 200) throws -> IPHTTPResponse {
    IPHTTPResponse(data: try JSONSerialization.data(withJSONObject: value), status: status)
}
func ipEnvelope(_ data: [String: Any], ip: String = "140.78.90.50") throws -> IPHTTPResponse {
    try ipResponse(["status": "ok", "status_code": 200, "cached": true,
                    "query": ["resource": ip], "data": data])
}

@Suite("IP literal and provider contracts") struct PublicIPContractTests {
    @Test(arguments: ["8.8.8.8", "140.78.90.50", "1.1.1.1", "2001:4860:4860::8888", "2606:4700:4700::1111", "2001:67c:2e8::1"])
    func ordinaryPublicLiterals(_ value: String) throws { #expect(try PublicIP(value).address == value) }
    @Test(arguments: ["0.0.0.0", "10.0.0.1", "100.64.0.1", "127.1.2.3", "169.254.169.254", "172.16.0.1", "172.31.255.255",
                      "192.168.0.1", "192.0.0.9", "192.0.2.1", "192.31.196.1", "192.52.193.1", "192.88.99.1", "192.175.48.1",
                      "198.18.0.1", "198.51.100.1", "203.0.113.1", "224.0.0.1", "239.255.255.255", "240.0.0.1", "255.255.255.255",
                      "::", "::1", "::ffff:8.8.8.8", "::ffff:127.0.0.1", "64:ff9b::808:808", "100::1", "100:0:0:1::1", "2001::1",
                      "2001:db8::1", "2001:20::1", "2002:808:808::1", "2620:4f:8000::1", "3fff::1", "fc00::1", "fd00::1", "fe80::1", "ff02::1",
                      "localhost", "node.example", "https://8.8.8.8", "8.8.8.8:443", "[2001:4860::1]", "fe80::1%en0", "/etc/hosts",
                      "127.1", "0x08080808", "010.0.0.1", "8.8.8.8/24", "8.8.8.8?key=x", "8.8.8.8\n9.9.9.9", "１.１.１.１"])
    func blockedTargets(_ value: String) { #expect(throws: IPCheckError.invalidIP) { try PublicIP(value) } }
    @Test func normalizesIPv6WithoutResolvingAnything() throws {
        #expect(try PublicIP(" 2001:4860:4860:0000:0000:0000:0000:8888 ").address == "2001:4860:4860::8888")
        #expect(IPPrefix("8.8.8.8/24") == nil)
        #expect(IPPrefix("8.8.8.0/24")?.contains(try PublicIP("8.8.8.8").bytes) == true)
        #expect(throws: IPCheckError.invalidIP) { try PublicIP("8.8.8.8" + String(repeating: " ", count: 200)) }
    }
    @Test func bootstrapLongestPrefixAndIndependentAllowlist() throws {
        let ip = try PublicIP("140.78.90.50")
        let data: [String: Any] = ["services": [
            [["0.0.0.0/0"], [RDAPRegistry.arin.base]], [["140.78.0.0/16"], ["http://rdap.db.ripe.net/", RDAPRegistry.ripe.base]]
        ]]
        #expect(try IPDataClient.registry(ip, bootstrap: data) == .ripe)
        for url in ["http://rdap.db.ripe.net/", "https://127.0.0.1/", "https://rdap.db.ripe.net.evil.invalid/", "https://rdap.db.ripe.net/private/"] {
            #expect(throws: IPCheckError.unapprovedRegistry) {
                try IPDataClient.registry(ip, bootstrap: ["services": [[["140.0.0.0/8"], [url]]]])
            }
        }
        #expect(throws: IPCheckError.unapprovedRegistry) {
            try IPDataClient.registry(ip, bootstrap: ["services": [[["140.0.0.0/8"], [RDAPRegistry.ripe.base, RDAPRegistry.arin.base]]]])
        }
    }
    @Test func registrationRangeHolderAndRegionAreNotGeolocation() throws {
        let ip = try PublicIP("140.78.90.50")
        let data: [String: Any] = ["objectClassName": "ip network", "startAddress": "140.78.0.0", "endAddress": "140.78.255.255",
            "name": "SYNTHETIC-NETWORK", "country": "AT", "entities": [
                ["roles": ["registrant"], "vcardArray": ["vcard", [["kind", [:], "text", "individual"], ["fn", [:], "text", "Do not collect this person"]]]],
                ["roles": ["registrant"], "vcardArray": ["vcard", [["kind", [:], "text", "org"], ["fn", [:], "text", "Synthetic registration holder"]]]]
            ], "links": [["href": "http://169.254.169.254/latest/meta-data/"]],
            "abuseConfidenceScore": 85, "totalReports": 12]
        let record = try IPDataClient.registration(ip, registry: .ripe, data: data)
        #expect(record.registrant == "Synthetic registration holder" && record.networkName == "SYNTHETIC-NETWORK" && record.country == "AT")
        // A synthetic historical-abuse payload inserted into a registration source
        // must NOT become risk evidence or an invented clean/malicious conclusion.
        var missing = data; missing.removeValue(forKey: "entities"); missing.removeValue(forKey: "country")
        #expect(try IPDataClient.registration(ip, registry: .ripe, data: missing).registrant == nil)
        #expect(try IPDataClient.registration(ip, registry: .ripe, data: missing).country == nil)
        missing["endAddress"] = "140.78.1.255"
        #expect(throws: IPCheckError.mismatchedTarget) { try IPDataClient.registration(ip, registry: .ripe, data: missing) }
    }
    @Test func multiOriginsUnknownFieldsAndWrongPrefix() throws {
        let ip = try PublicIP("140.78.90.50")
        let n = try IPDataClient.network(ip, data: ["prefix": "140.78.0.0/16", "asns": ["64500", 64501]])
        #expect(n.asns == [64500, 64501])
        let overview = try IPDataClient.overview(ip, expected: "140.78.0.0/16", data: ["resource": "140.78.0.0/16", "announced": true,
            "asns": [["asn": 64501, "holder": "Synthetic transit"], ["asn": 64500]]])
        #expect(overview.origins.count == 2 && overview.origins[1].holder == nil)
        #expect(try IPDataClient.network(ip, data: [:]) == IPNetwork(prefix: nil, asns: []))
        #expect(throws: IPCheckError.mismatchedTarget) { try IPDataClient.network(ip, data: ["prefix": "8.8.8.0/24"]) }
        #expect(throws: IPCheckError.mismatchedTarget) { try IPDataClient.network(ip, data: ["prefix": "0.0.0.0/0"]) }
        #expect(throws: IPCheckError.mismatchedTarget) { try IPDataClient.network(ip, data: ["prefix": "140.78.0.0/16", "ip": "8.8.8.8"]) }
        #expect(throws: IPCheckError.mismatchedTarget) { try IPDataClient.network(ip, data: ["prefix": "140.78.0.0/16", "resource": "8.8.8.8"]) }
        #expect(throws: IPCheckError.invalidResponse) { try IPDataClient.network(ip, data: ["asns": [true]]) }
        #expect(throws: IPCheckError.invalidResponse) { try IPDataClient.network(ip, data: ["asns": [64500, 64500]]) }
    }
    @Test func fixedGETRequestsCarryOnlyPublicTargetAndNoCredentials() async throws {
        let bootstrap = try ipResponse(["services": [[["140.0.0.0/8"], [RDAPRegistry.ripe.base]]]])
        let rdap = try ipResponse(["objectClassName": "ip network", "startAddress": "140.78.0.0", "endAddress": "140.78.255.255"])
        let transport = IPFixtureTransport([bootstrap, rdap, try ipEnvelope(["prefix": "140.78.0.0/16", "asns": ["64500"]])])
        let c = IPDataClient(transport: transport), ip = try PublicIP("140.78.90.50")
        _ = try await c.lookup(ip, source: .registration)
        _ = try await c.lookup(ip, source: .network)
        let requests = await transport.requests
        #expect(requests.count == 3)
        for request in requests {
            #expect(IPRequestPolicy.allowed(request) && request.httpMethod == "GET" && request.httpBody == nil && !request.httpShouldHandleCookies)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.url?.absoluteString.contains("synthetic-admin") == false)
        }
        #expect(requests[1].url?.host == "rdap.db.ripe.net") // referral was not consulted
    }
    @Test func onlyOneExactIPApprovedRIRTransferNoArbitraryReferrals() async throws {
        let ip = try PublicIP("140.78.90.50")
        let bootstrap = try ipResponse(["services": [[["140.0.0.0/8"], [RDAPRegistry.arin.base]]]])
        let body = try ipResponse(["objectClassName": "ip network", "startAddress": "140.78.0.0", "endAddress": "140.78.255.255"])
        let approved = IPHTTPResponse(data: Data(), status: 303, redirectLocation: RDAPRegistry.ripe.base + "ip/" + ip.address)
        let transport = IPFixtureTransport([bootstrap, approved, body])
        let result = try await IPDataClient(transport: transport).lookup(ip, source: .registration)
        #expect(result.endpoint?.host == "rdap.db.ripe.net" && result.reason.contains("受控"))
        #expect(await transport.requests.count == 3)
        for target in ["http://rdap.db.ripe.net/ip/140.78.90.50", "https://169.254.169.254/", "https://rdap.db.ripe.net/ip/8.8.8.8",
                       "https://rdap.db.ripe.net/ip/140.78.90.50?key=secret", "https://rdap.db.ripe.net.evil.invalid/ip/140.78.90.50",
                       RDAPRegistry.lacnic.base + "ip/140.78.90.50"] {
            let t = IPFixtureTransport([bootstrap, IPHTTPResponse(data: Data(), status: 303, redirectLocation: target)])
            await #expect(throws: IPCheckError.redirect) { try await IPDataClient(transport: t).lookup(ip, source: .registration) }
            #expect(await t.requests.count == 2)
        }
        let loop = IPFixtureTransport([bootstrap, approved, IPHTTPResponse(data: Data(), status: 303, redirectLocation: RDAPRegistry.arin.base + "ip/" + ip.address)])
        await #expect(throws: IPCheckError.redirect) { try await IPDataClient(transport: loop).lookup(ip, source: .registration) }
        #expect(await loop.requests.count == 3)
    }
    @Test(arguments: [301, 302, 401, 403, 402, 429, 503])
    func explicitHTTPFailureNeverTurnsIntoZeroRisk(_ status: Int) async throws {
        let transport = IPFixtureTransport([IPHTTPResponse(data: Data("sensitive-reflected-body".utf8), status: status, retryAfter: "120")])
        do {
            _ = try await IPDataClient(transport: transport).lookup(PublicIP("140.78.90.50"), source: .network)
            Issue.record("unexpected success")
        } catch {
            #expect(error is IPCheckError)
            #expect(!error.localizedDescription.contains("sensitive-reflected-body"))
            if status == 429 { #expect(error as? IPCheckError == .rateLimited(120)) }
        }
    }
    @Test func malformedOversizedBusinessFailureAndMismatchedIP() async throws {
        let ip = try PublicIP("140.78.90.50")
        let values = [IPHTTPResponse(data: Data("not-json".utf8)), IPHTTPResponse(data: Data(repeating: 65, count: IPRequestPolicy.maximumBytes + 1)),
            try ipResponse(["status": "error", "status_code": 200, "data": [:]]),
            try ipEnvelope(["prefix": "140.78.0.0/16", "asns": [64500]], ip: "8.8.8.8")]
        for value in values {
            let client = IPDataClient(transport: IPFixtureTransport([value]))
            await #expect(throws: IPCheckError.self) { try await client.lookup(ip, source: .network) }
        }
    }
    @Test func arbitraryURLsTokensAndSpecialTargetsRejectedBeforeSession() {
        let urls = ["http://stat.ripe.net/data/network-info/data.json?resource=8.8.8.8", "https://127.0.0.1/", "https://stat.ripe.net.evil.invalid/",
            "https://stat.ripe.net/data/network-info/data.json?resource=127.0.0.1", "https://stat.ripe.net/data/network-info/data.json?resource=8.8.8.8&key=secret",
            "https://stat.ripe.net/data/prefix-overview/data.json?resource=192.168.0.0/16", "https://rdap.arin.net/registry/ip/169.254.169.254"]
        for url in urls { #expect(!IPRequestPolicy.allowed(IPRequestPolicy.request(URL(string: url)!))) }
        var request = IPRequestPolicy.request(URL(string: "https://data.iana.org/rdap/ipv4.json")!)
        request.setValue("synthetic-secret", forHTTPHeaderField: "Authorization")
        #expect(!IPRequestPolicy.allowed(request))
    }
}

actor IPMockLookup: IPLookup {
    var calls: [IPSource] = []
    var delay: Duration = .zero
    var failure: IPCheckError?
    var wrongTarget = false
    var missing = false
    func configure(delay: Duration = .zero, failure: IPCheckError? = nil, wrongTarget: Bool = false, missing: Bool = false) {
        self.delay = delay; self.failure = failure; self.wrongTarget = wrongTarget; self.missing = missing
    }
    func lookup(_ ip: PublicIP, source: IPSource, prefix: String?) async throws -> IPEvidence {
        calls.append(source)
        let d = delay, f = failure, wrong = wrongTarget, absent = missing
        if d != .zero { try? await Task.sleep(for: d) } // Deliberately late, to verify generation fencing.
        if let f { throw f }
        let payload: IPPayload
        switch source {
        case .registration: payload = .registration(IPRegistration(registry: .ripe, networkName: "SYNTHETIC", registrant: nil, country: nil, start: ip.address, end: ip.address, changedAt: nil))
        case .network: payload = .network(IPNetwork(prefix: absent ? nil : (ip.isIPv6 ? "2001:4860::/32" : "140.78.0.0/16"), asns: absent ? [] : [64500, 64501]))
        case .prefix: payload = .prefix(IPPrefixOverview(prefix: prefix!, announced: true, origins: [.init(asn: 64502, holder: "Synthetic different RIS sample")]))
        }
        return IPEvidence(source: source, ip: wrong ? try PublicIP("8.8.8.8") : ip,
            state: absent ? .insufficient : .obtained, value: payload, reason: "Explicitly synthetic fixture")
    }
}

@Suite("explicit queries and session evidence") @MainActor struct PublicIPStoreTests {
    final class Clock { var now = Date() }
    @Test func noQueryOnOpenConsentCancelTargetChangeAndClose() async throws {
        let mock = IPMockLookup(), store = IPCheckStore(client: IPMockLookup())
        store.open(host: "node.example")
        #expect(store.input.isEmpty)
        store.changeInput("140.78.90.50" + String(repeating: " ", count: 256) + "not-an-IP")
        #expect(store.normalized == nil)
        let s = IPCheckStore(client: mock)
        s.open(host: "140.78.90.50")
        #expect(await mock.calls.isEmpty)
        let intent = try s.prepare()
        #expect(s.begin(intent, authorized: false) == nil)
        s.changeInput("8.8.8.8")
        #expect(s.begin(intent, authorized: true) == nil)
        #expect(await mock.calls.isEmpty)
        s.close()
        #expect(s.currentEvidence.isEmpty && s.input.isEmpty)
    }
    @Test func multipleOriginsConflictsExpiryAndNewQueryNeverReusesOldData() async throws {
        let mock = IPMockLookup(), clock = Clock(), s = IPCheckStore(client: IPMockLookup())
        s.close()
        let store = IPCheckStore(client: mock, now: { clock.now })
        store.open(host: "140.78.90.50")
        await store.begin(try store.prepare(), authorized: true)?.value
        #expect(store.currentEvidence.count == 3 && store.originConflict)
        #expect(store.begin(try store.prepare(), authorized: true) == nil) // user-rate guard
        clock.now += 301
        #expect(store.expired && store.currentEvidence.isEmpty)
        await mock.configure(delay: .milliseconds(50))
        let pending = store.begin(try store.prepare(), authorized: true)
        #expect(store.currentEvidence.isEmpty && store.busy)
        while await mock.calls.count < 4 { await Task.yield() }
        store.cancel(); await pending?.value
        #expect(!store.busy && store.currentEvidence.isEmpty)
    }
    @Test func cancellationConcurrencyAndInputChangeFenceLateResults() async throws {
        let mock = IPMockLookup(); await mock.configure(delay: .milliseconds(40))
        let s = IPCheckStore(client: mock); s.open(host: "140.78.90.50")
        let intent = try s.prepare(), first = s.begin(intent, authorized: true)
        #expect(s.begin(intent, authorized: true) == nil)
        while await mock.calls.isEmpty { await Task.yield() }
        s.changeInput("8.8.8.8")
        await first?.value
        #expect(s.currentEvidence.isEmpty && !s.busy)
        s.open(host: "2001:4860:4860::8888")
        // open/clear do not remove the same-session retry interval.
        #expect(s.remainingWait > 0)
    }
    @Test(arguments: [IPCheckError.authorization, .payment, .rateLimited(90), .timeout, .network, .invalidResponse])
    func independentFailureStates(_ error: IPCheckError) async throws {
        let mock = IPMockLookup(); await mock.configure(failure: error)
        let s = IPCheckStore(client: mock); s.open(host: "140.78.90.50")
        await s.begin(try s.prepare(), authorized: true)?.value
        #expect(s.currentEvidence.count == 3)
        #expect(s.currentEvidence.allSatisfy { $0.value == nil && $0.state != .obtained })
        #expect(await mock.calls == [.registration, .network]) // no prefix when network unavailable
    }
    @Test func missingDataDoesNotBecomeZeroAndMismatchedTargetIsRejected() async throws {
        let mock = IPMockLookup(); await mock.configure(wrongTarget: true)
        let s = IPCheckStore(client: mock); s.open(host: "140.78.90.50")
        await s.begin(try s.prepare(), authorized: true)?.value
        #expect(s.currentEvidence.filter { $0.state == .failed }.count == 2)
        #expect(s.currentEvidence.allSatisfy { $0.value == nil })
        let m = IPMockLookup(); await m.configure(missing: true)
        let empty = IPCheckStore(client: m); empty.open(host: "140.78.90.50")
        await empty.begin(try empty.prepare(), authorized: true)?.value
        #expect(empty.currentEvidence.allSatisfy { $0.state == .insufficient })
        #expect(await m.calls == [.registration, .network])
    }
}

import Darwin
import Foundation
import Testing
@testable import NodeNookCore

func dropFixture(_ family: DropFamily = .v4, at date: Date = Date(), cidrs: [String]? = nil, sblIDs: [String]? = nil,
                 mutate: ((inout [String: Any]) -> Void)? = nil) throws -> Data {
    let ranges = cidrs ?? (family == .v4 ? ["9.9.9.0/24"] : ["2001:4860::/32"])
    var data = Data()
    for (index, cidr) in ranges.enumerated() {
        data.append(try JSONSerialization.data(withJSONObject: ["cidr": cidr, "sblid": sblIDs?[index] ?? "SBL999999", "rir": "arin"], options: [.sortedKeys]))
        data.append(10)
    }
    var meta: [String: Any] = ["type": "metadata", "timestamp": Int(date.timeIntervalSince1970), "size": data.count,
        "records": ranges.count, "copyright": "SYNTHETIC TEST ONLY — The Spamhaus Project", "terms": "https://www.spamhaus.org/drop/terms/"]
    mutate?(&meta)
    data.append(try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])); data.append(10)
    return data
}
func dropTestDirectory() throws -> URL {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent(".build/drop-tests/" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return url
}
actor DropFixtureTransport: IPQueryTransport {
    var responses: [IPHTTPResponse]
    private(set) var requests: [URLRequest] = []
    var delay: Duration = .zero
    var failure: URLError?
    init(_ values: [IPHTTPResponse]) { responses = values }
    func configure(delay: Duration = .zero, failure: URLError? = nil) { self.delay = delay; self.failure = failure }
    func send(_ request: URLRequest) async throws -> IPHTTPResponse {
        requests.append(request)
        if delay != .zero { try? await Task.sleep(for: delay) }
        if let failure { throw failure }
        guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }
}

@Suite("DROP strict format and local CIDR evidence") struct DropFormatTests {
    @Test func ipv4BoundariesAdjacentAndOverlaps() throws {
        let list = try DropList.parse(dropFixture(cidrs: ["9.9.0.0/16", "9.9.9.0/24"]), family: .v4)
        #expect(list.matches(try PublicIP("9.9.9.1")).map(\.cidr) == ["9.9.9.0/24", "9.9.0.0/16"])
        #expect(list.matches(try PublicIP("9.9.9.255")).count == 2)
        #expect(list.matches(try PublicIP("9.9.10.0")).count == 1)
        #expect(list.matches(try PublicIP("9.10.0.0")).isEmpty)
        #expect(list.matches(try PublicIP("2001:4860::1")).isEmpty)
    }
    @Test func ipv6BoundaryAndAdjacent() throws {
        let list = try DropList.parse(dropFixture(.v6, cidrs: ["2001:4860:4860::/48"]), family: .v6)
        #expect(list.matches(try PublicIP("2001:4860:4860::8888")).count == 1)
        #expect(list.matches(try PublicIP("2001:4860:4860:ffff:ffff:ffff:ffff:ffff")).count == 1)
        #expect(list.matches(try PublicIP("2001:4860:4861::")).isEmpty)
    }
    @Test func sameCIDRWithDistinctOfficialRecordsIsPreserved() throws {
        let list = try DropList.parse(dropFixture(cidrs: ["9.9.9.0/24", "9.9.9.0/24"],
            sblIDs: ["SBL999998", "SBL999999"]), family: .v4)
        #expect(list.entries.count == 2)
        #expect(Set(list.matches(try PublicIP("9.9.9.1")).map(\.sblID)) == ["SBL999998", "SBL999999"])
    }
    @Test func unknownKeysEmptyMalformedAndMetadataNotLastFailClosed() throws {
        for data in [Data(), Data("[]".utf8), Data("not json".utf8), try dropFixture(cidrs: []),
                     try dropFixture(mutate: { $0["new_schema"] = true }),
                     try dropFixture(mutate: { $0["records"] = 0 }),
                     try dropFixture(mutate: { $0["size"] = 0 }),
                     try dropFixture(mutate: { $0["copyright"] = "missing ownership" }),
                     try dropFixture(mutate: { $0["terms"] = "https://evil.invalid/" })] {
            #expect(throws: DropError.self) { try DropList.parse(data, family: .v4) }
        }
        let raw = try dropFixture(), lines = raw.split(separator: 10)
        var swapped = Data(lines[1]); swapped.append(10); swapped.append(contentsOf: lines[0]); swapped.append(10)
        #expect(throws: DropError.self) { try DropList.parse(swapped, family: .v4) }
    }
    @Test func wrongTimestampsAndExpiredNeverBecomeCurrent() throws {
        for value: Any in [true, -1, 1234, "1790000000", Double.infinity.isFinite ? 0 : NSNull(), Date().timeIntervalSince1970 + 3600] {
            let data = try dropFixture(mutate: { $0["timestamp"] = value })
            #expect(throws: DropError.self) { try DropList.parse(data, family: .v4) }
        }
        let now = Date(), old = try DropList.parse(dropFixture(at: now.addingTimeInterval(-93_601)), family: .v4, now: now)
        #expect(!old.fresh(at: now))
        #expect(try DropList.parse(dropFixture(at: now), family: .v4).copyright.hasPrefix("SYNTHETIC"))
    }
    @Test func abnormalDuplicateAndMixedFamilyRangesRejected() throws {
        for ranges in [["9.9.9.1/24"], ["0.0.0.0/0"], ["10.0.0.0/8"], ["9.9.9.0/33"],
                       ["9.9.9.0/24", "9.9.9.0/24"], ["2001:4860::/32"]] {
            #expect(throws: DropError.self) { try DropList.parse(dropFixture(cidrs: ranges), family: .v4) }
        }
    }
    @Test func onlyExactDownloadOriginsNeverCarryAnIPOrCredential() throws {
        for f in DropFamily.allCases {
            let r = IPRequestPolicy.request(f.source)
            #expect(IPRequestPolicy.allowed(r) && r.url?.query == nil && r.httpMethod == "GET" && r.httpBody == nil)
            #expect(r.value(forHTTPHeaderField: "Authorization") == nil && r.value(forHTTPHeaderField: "Cookie") == nil)
        }
        for s in ["https://www.spamhaus.org/drop/drop_v4.json?ip=9.9.9.1", "http://www.spamhaus.org/drop/drop_v4.json",
                  "https://www.spamhaus.org.evil.invalid/drop/drop_v4.json", "https://www.spamhaus.org/drop/other.json"] {
            #expect(!IPRequestPolicy.allowed(IPRequestPolicy.request(URL(string: s)!)))
        }
        #expect(throws: IPCheckError.invalidResponse) { try IPRequestPolicy.validate(IPHTTPResponse(data: Data(), contentType: "text/json")) }
        try IPRequestPolicy.validate(IPHTTPResponse(data: Data(), contentType: "text/json; charset=UTF-8"), allowDROP: true)
    }
}

@Suite("DROP durable cooldown and cache safety") struct DropCacheTests {
    @Test func physicalTemporaryDirectoryCacheRoundTripDoesNotReintroduceVarAlias() async throws {
        let lexical = FileManager.default.temporaryDirectory
        let pointer = try #require(realpath(lexical.path, nil))
        defer { free(pointer) }
        let physical = URL(fileURLWithPath: String(cString: pointer), isDirectory: true)
        let name = "nodenook-drop-cache-" + UUID().uuidString
        let directory = physical.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(), raw = try dropFixture(at: now)
        let transport = DropFixtureTransport([IPHTTPResponse(data: raw, contentType: "text/json")])
        let repository = DropRepository(directory: directory, transport: transport)
        let downloaded = try await repository.update(.v4, now: now)
        #expect(downloaded.list?.entries.count == 1)
        let restored = try await repository.read(.v4, now: now)
        #expect(restored.list?.generatedAt == downloaded.list?.generatedAt)
        #expect(await transport.requests.count == 1)
        // An explicitly aliased parent still fails O_NOFOLLOW; the fix accepts
        // the actual physical path rather than relaxing symlink protections.
        if lexical.path != physical.path {
            let alias = lexical.appendingPathComponent(name, isDirectory: true)
            #expect(throws: DropError.self) { try DropCache(directory: alias).load(.v4, now: now) }
        }
    }
    @Test func actualCacheRoundTripMetadataAndNoHistory() async throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(), raw = try dropFixture(at: now), transport = DropFixtureTransport([IPHTTPResponse(data: raw, contentType: "text/json")])
        let repo = DropRepository(directory: dir, transport: transport)
        #expect(try await repo.read(.v4, now: now).list == nil)
        let result = try await repo.update(.v4, now: now)
        #expect(result.list?.entries.count == 1 && result.downloadedAt == now && !result.interrupted)
        let restored = try await DropRepository(directory: dir, transport: transport).read(.v4, now: now)
        #expect(restored.list?.copyright == result.list?.copyright && restored.nextUpdate == now.addingTimeInterval(86_400))
        let path = dir.appendingPathComponent("drop-v4.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
        #expect(Set(json.keys).isDisjoint(with: ["ip", "matches", "query", "history", "token"]))
        #expect(Data(base64Encoded: json["raw"] as! String) == raw)
        #expect((try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
    @Test func twentyFourHoursSurviveNewRepositoryAndArePerFamily() async throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(), t = DropFixtureTransport([IPHTTPResponse(data: try dropFixture(at: now)), IPHTTPResponse(data: try dropFixture(.v6, at: now)), IPHTTPResponse(data: try dropFixture(at: now.addingTimeInterval(86_400)))])
        let first = DropRepository(directory: dir, transport: t)
        _ = try await first.update(.v4, now: now)
        let second = DropRepository(directory: dir, transport: t)
        await #expect(throws: DropError.self) { try await second.update(.v4, now: now.addingTimeInterval(86_399)) }
        _ = try await second.update(.v6, now: now)
        _ = try await second.update(.v4, now: now.addingTimeInterval(86_400))
        #expect(await t.requests.count == 3)
    }
    @Test func failureAndRedirectConsumeCooldownAndDoNotExposeOldVerdict() async throws {
        for response in [IPHTTPResponse(data: Data(), status: 302, redirectLocation: "http://169.254.169.254/"),
                         IPHTTPResponse(data: Data("bad".utf8)), IPHTTPResponse(data: Data(), status: 401),
                         IPHTTPResponse(data: Data(), status: 403), IPHTTPResponse(data: Data(), status: 429, retryAfter: "172800"),
                         IPHTTPResponse(data: Data(repeating: 65, count: 1_048_577))] {
            let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
            let now = Date(), t = DropFixtureTransport([response]), repo = DropRepository(directory: dir, transport: t)
            do { _ = try await repo.update(.v4, now: now); Issue.record("unexpected success") } catch {}
            let saved = try await repo.read(.v4, now: now)
            #expect(saved.interrupted && saved.nextUpdate! >= now.addingTimeInterval(86_400))
            await #expect(throws: DropError.self) { try await repo.update(.v4, now: now.addingTimeInterval(10)) }
            #expect(await t.requests.count == 1)
        }
    }
    @Test func timeoutAndCancelledDownloadRemainFailedAcrossRestart() async throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(), t = DropFixtureTransport([IPHTTPResponse(data: try dropFixture(at: now))])
        await t.configure(delay: .milliseconds(80))
        let repo = DropRepository(directory: dir, transport: t), task = Task { try await repo.update(.v4, now: now) }
        while await t.requests.isEmpty { await Task.yield() }
        task.cancel(); do { _ = try await task.value; Issue.record("cancel should fail") } catch {}
        #expect(try await DropRepository(directory: dir, transport: t).read(.v4, now: now).interrupted)
        let other = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: other) }
        await t.configure(failure: URLError(.timedOut))
        await #expect(throws: URLError.self) { try await DropRepository(directory: other, transport: t).update(.v4, now: now) }
    }
    @Test func concurrentRepositoriesCannotReserveTwoDownloads() async throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(), t = DropFixtureTransport([IPHTTPResponse(data: try dropFixture(at: now))])
        await t.configure(delay: .milliseconds(70))
        let a = DropRepository(directory: dir, transport: t), b = DropRepository(directory: dir, transport: t)
        async let one: Void = { do { _ = try await a.update(.v4, now: now) } catch {} }()
        async let two: Void = { do { _ = try await b.update(.v4, now: now) } catch {} }()
        _ = await (one, two)
        #expect(await t.requests.count == 1)
    }
    @Test func corruptCacheSymlinkHardlinkAndOpenPermissionsFailClosed() throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DropCache(directory: dir), now = Date()
        let attempt = try cache.reserve(.v4, now: now); try cache.complete(attempt, raw: dropFixture(at: now), now: now)
        let path = dir.appendingPathComponent("drop-v4.json"), original = try Data(contentsOf: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        #expect(throws: DropError.self) { try cache.load(.v4) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        let link = dir.appendingPathComponent("copy")
        try FileManager.default.linkItem(at: path, to: link)
        #expect(throws: DropError.self) { try cache.load(.v4) }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: link)
        #expect(throws: DropError.self) { try cache.load(.v4) }
        try FileManager.default.removeItem(at: path)
        try original.write(to: path); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        try Data("broken".utf8).write(to: path)
        #expect(throws: DropError.self) { try cache.load(.v4) }
    }
    @Test func oversizedAtomicReplacementLeavesReceiptUnchangedAndNoTemps() throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DropCache(directory: dir), attempt = try cache.reserve(.v4, now: Date())
        let path = dir.appendingPathComponent("drop-v4.json"), old = try Data(contentsOf: path)
        #expect(throws: DropError.self) { try cache.complete(attempt, raw: Data(repeating: 65, count: 2_000_000), now: Date()) }
        #expect(try Data(contentsOf: path) == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".drop-") })
    }
    @Test func futureReceiptAndSymlinkedCacheDirectoryFailClosed() throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DropCache(directory: dir), now = Date()
        let attempt = try cache.reserve(.v4, now: now)
        try cache.complete(attempt, raw: dropFixture(at: now), now: now)
        let path = dir.appendingPathComponent("drop-v4.json"), original = try Data(contentsOf: path)
        var receipt = try JSONDecoder().decode(DropReceipt.self, from: original)
        receipt = DropReceipt(family: .v4, attemptID: receipt.attemptID, attemptedAt: now.addingTimeInterval(3600),
            downloadedAt: now, raw: receipt.raw, pending: false, failed: false)
        try JSONEncoder().encode(receipt).write(to: path)
        #expect(throws: DropError.self) { try cache.load(.v4, now: now) }
        #expect(throws: DropError.self) { try cache.reserve(.v4, now: now) }
        let link = dir.appendingPathComponent("linked-directory")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(throws: DropError.self) { try DropCache(directory: link).load(.v4) }
    }
    @Test func staleDownloadFailsAndCachedListAgesOut() async throws {
        let dir = try dropTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(), t = DropFixtureTransport([IPHTTPResponse(data: try dropFixture(at: now.addingTimeInterval(-94_000)))])
        await #expect(throws: DropError.outdated) { try await DropRepository(directory: dir, transport: t).update(.v4, now: now) }
        let cache = DropCache(directory: dir), receipt = try cache.load(.v4)!
        #expect(receipt.failed && !receipt.pending)
    }
}

actor DropStoreFixture: DropProviding {
    var list: DropList?
    var next: Date?
    var interrupted = false
    var wrongFamily = false
    var delay: Duration = .zero
    var failure = false
    private(set) var reads = 0
    private(set) var updates = 0
    func configure(list: DropList? = nil, delay: Duration = .zero, interrupted: Bool = false, wrongFamily: Bool = false, failure: Bool = false) {
        self.list = list; self.delay = delay; self.interrupted = interrupted; self.wrongFamily = wrongFamily; self.failure = failure
    }
    func read(_ family: DropFamily, now: Date) async throws -> DropSnapshot {
        reads += 1
        return try await answer(family, now: now)
    }
    func update(_ family: DropFamily, now: Date) async throws -> DropSnapshot {
        updates += 1; next = now.addingTimeInterval(86_400)
        return try await answer(family, now: now)
    }
    private func answer(_ family: DropFamily, now: Date) async throws -> DropSnapshot {
        let saved = list, wrong = wrongFamily, fail = failure
        if delay != .zero { try? await Task.sleep(for: delay) }
        if fail { throw IPCheckError.timeout }
        return DropSnapshot(family: wrong ? .v6 : family, list: saved, downloadedAt: saved == nil ? nil : now,
                            nextUpdate: next, interrupted: interrupted)
    }
}
@Suite("DROP session and privacy lifecycle") @MainActor struct DropStoreTests {
    @Test func explicitConsentAndLocalReadAreDifferentActions() async throws {
        let p = DropStoreFixture(), now = Date(), ip = try PublicIP("9.9.9.1")
        let s = DropCheckStore(provider: p); s.open()
        #expect(s.update(ip, authorized: false) == nil)
        let updates = await p.updates, reads = await p.reads
        #expect(updates == 0 && reads == 0)
        await s.check(ip)?.value
        #expect(s.title == "尚未下载" && s.currentResult == nil)
        await p.configure(list: try DropList.parse(dropFixture(at: now), family: .v4))
        await s.update(ip, authorized: true)?.value
        #expect(s.title == "命中 Spamhaus DROP" && s.currentResult?.ip == ip && !s.canUpdate)
        #expect(s.explanation.contains("不等于已证明"))
        await s.check(try PublicIP("9.9.10.1"))?.value
        #expect(s.title == "未命中当前名单" && s.explanation.contains("不代表纯净"))
        #expect(await p.updates == 1)
    }
    @Test func expiredListAndFiveMinuteResultNeverRemainCurrent() async throws {
        let p = DropStoreFixture(), date = Date()
        var clock = date
        let s = DropCheckStore(provider: p, now: { clock }); s.open()
        await p.configure(list: try DropList.parse(dropFixture(at: date), family: .v4))
        await s.check(try PublicIP("9.9.9.1"))?.value
        clock += 301
        #expect(s.currentResult == nil && s.title == "核对结果已过期")
        clock = date.addingTimeInterval(93_601)
        #expect(s.currentResult == nil && s.title == "名单已过期")
    }
    @Test func cancelledClosedAndChangedInputFenceLateResults() async throws {
        let p = DropStoreFixture(), date = Date(), s = IPCheckStore(drop: DropCheckStore(provider: p))
        await p.configure(list: try DropList.parse(dropFixture(at: date), family: .v4), delay: .milliseconds(70))
        s.open(host: "9.9.9.1")
        let a = s.drop.check(s.normalized!)
        while await p.reads == 0 { await Task.yield() }
        s.changeInput("1.1.1.1"); await a?.value
        #expect(s.drop.result == nil && !s.drop.busy)
        let b = s.drop.check(s.normalized!); s.close(); await b?.value
        let rejected = s.drop.check(try PublicIP("9.9.9.1"))
        #expect(s.drop.currentResult == nil && rejected == nil)
        s.open(host: "9.9.9.1")
        let c = s.drop.update(s.normalized!, authorized: true)
        while await p.updates == 0 { await Task.yield() }
        s.drop.cancel(); await c?.value
        #expect(s.drop.snapshot == nil && s.drop.result == nil)
    }
    @Test func wrongFamilyAndInterruptedCacheNeverPublishAnUnlistedVerdict() async throws {
        let p = DropStoreFixture(), s = DropCheckStore(provider: p); s.open()
        await p.configure(list: try DropList.parse(dropFixture(), family: .v4), wrongFamily: true)
        await s.check(try PublicIP("9.9.9.1"))?.value
        #expect(s.title == "名单不可用" && s.currentResult == nil)
        await p.configure(list: try DropList.parse(dropFixture(), family: .v4), interrupted: true)
        await s.check(try PublicIP("9.9.9.1"))?.value
        #expect(s.title == "名单不可用" && s.currentResult == nil)
    }
    @Test func localFailureDoesNotEraseIndependentRDAPEvidence() async throws {
        let p = DropStoreFixture(), s = IPCheckStore(client: IPMockLookup(), drop: DropCheckStore(provider: p))
        s.open(host: "140.78.90.50")
        await s.begin(try s.prepare(), authorized: true)?.value
        #expect(!s.currentEvidence.isEmpty)
        await p.configure(failure: true)
        await s.drop.update(s.normalized!, authorized: true)?.value
        #expect(s.drop.currentResult == nil && !s.currentEvidence.isEmpty)
        s.clear(); #expect(s.drop.snapshot == nil && s.currentEvidence.isEmpty)
    }
}
