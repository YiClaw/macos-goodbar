import AppKit
import Foundation

private func check(_ condition: Bool, _ description: String, line: UInt = #line) {
    guard condition else { fatalError("FAIL line \(line): \(description)") }
}

private struct Step: Sendable {
    let host: String
    let path: String
    let method: String
    var query: [String: String] = [:]
    var headers: [String: String] = [:]
    var status = 200
    var retryAfter: TimeInterval?
    let json: String
}

private actor HTTPFixture {
    var steps: [Step]

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) throws -> WorkBuddyHTTPResponse {
        guard let expected = steps.first else { fatalError("Unexpected request") }
        steps.removeFirst()
        check(request.url?.scheme == "https" && request.url?.host == expected.host, "official product host")
        check(request.url?.path == expected.path && request.httpMethod == expected.method, "read or authorization route")
        check(request.value(forHTTPHeaderField: "Cookie") == nil, "no ambient browser session cookies")
        check(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("WorkBuddy/") == true, "vendor protocol UA")
        for (name, value) in expected.headers {
            check(request.value(forHTTPHeaderField: name) == value, "request header \(name)")
        }
        if expected.headers["Authorization"] == nil {
            check(request.value(forHTTPHeaderField: "Authorization") == nil, "no authorization on device flow polling")
        }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        check(query.count == expected.query.count, "encoded query must not inject items")
        for (name, value) in expected.query {
            check(query.first { $0.name == name }?.value == value, "query \(name)")
        }
        return WorkBuddyHTTPResponse(status: expected.status, data: Data(expected.json.utf8), retryAfter: expected.retryAfter)
    }
}

private let baseTime = Date(timeIntervalSince1970: 1_798_550_000)

private func account(_ product: WorkBuddyProduct, _ uid: String, enterprise: String? = nil, version: Int = 1) -> WorkBuddyAccount {
    let id = WorkBuddyAccountID(product: product, uid: uid, enterpriseID: enterprise)
    let credential = WorkBuddyCredential(accessToken: "mock-access-\(version)", refreshToken: "mock-refresh-\(version)",
                                         expiresAt: baseTime.addingTimeInterval(3600), refreshExpiresAt: baseTime.addingTimeInterval(7200),
                                         domain: product == .domestic ? "www.codebuddy.cn" : "www.workbuddy.ai")
    return WorkBuddyAccount(id: id, name: "同名测试账号", credential: credential)
}

@MainActor
private func testWireProtocol() async throws {
    for product in WorkBuddyProduct.allCases {
        let host = product == .domestic ? "www.codebuddy.cn" : "www.workbuddy.ai"
        let state = "fixture&literal=+%/状态"
        let query = ["state": state]
        let signed = ["Authorization": "Bearer mock-initial", "X-Domain": host]
        let billing = signed.merging(["X-User-Id": "test-uid", "Origin": "https://\(host)"]) { first, _ in first }
        let summary = "/billing/meter/get-user-resource-summary"
        let detail = "/billing/meter/get-user-resource"
        var steps = [
            Step(host: host, path: "/v2/plugin/auth/state", method: "POST", query: ["platform": product.rawValue],
                 headers: ["X-No-Authorization": "true"], json: """
                 {"code":0,"data":{"state":"\(state)","authUrl":"https://\(host)/login?from=fixture"}}
                 """),
            Step(host: host, path: "/v2/plugin/auth/token", method: "GET", query: query, json: #"{"code":11217}"#),
            Step(host: host, path: "/v2/plugin/auth/token", method: "GET", query: query, json: #"{"code":0,"data":{"accessToken":""}}"#),
            Step(host: host, path: "/v2/plugin/auth/token", method: "GET", query: query, json: """
                 {"code":"200","data":{"accessToken":"mock-initial","refreshToken":"mock-refresh","domain":"\(host)","expiresIn":"3600"}}
                 """),
            Step(host: host, path: "/v2/plugin/login/account", method: "GET", query: query, headers: signed, json: #"{"code":12151}"#),
            Step(host: host, path: "/v2/plugin/login/account", method: "GET", query: query, headers: signed, json: #"{"code":0,"data":{"uid":"test-uid","nickname":"模拟同名账号"}}"#)
        ]
        if product == .domestic {
            steps += [
                Step(host: host, path: summary, method: "POST", headers: billing, json: #"""
                {"code":0,"data":{"SubscriptionPackageCode":"plan-1","CreditGroups":[{"Kind":"plan_base","CycleTotalCapacity":"20","CycleUsedCapacity":"20"}],"Packages":[{"PackageCode":"plan-1","CycleTotalCapacity":"20","CycleUsedCapacity":"20"},{"PackageCode":"wallet","CycleRemainCapacity":"2.25"}]}}
                """#),
                Step(host: host, path: "/billing/meter/get-user-resource-paid-packages", method: "POST", headers: billing, json: #"""
                {"code":0,"data":{"Accounts":[{"PackageCode":"plan-1","CycleEndTime":"2027-01-01 08:00:00"}]}}
                """#),
                Step(host: host, path: "/billing/meter/get-user-resource-free-packages", method: "POST", headers: billing, json: #"""
                {"code":0,"data":{"Accounts":[{"PackageCode":"wallet","CycleCapacityRemainPrecise":"2.25","DeductionEndTime":1798848000000}]}}
                """#)
            ]
        } else {
            steps += [
                Step(host: host, path: summary, method: "POST", headers: billing, status: 404, json: ""),
                Step(host: host, path: "/v2" + summary, method: "POST", headers: billing, status: 404, json: ""),
                Step(host: host, path: detail, method: "POST", headers: billing, status: 404, json: ""),
                Step(host: host, path: "/v2" + detail, method: "POST", headers: billing, json: #"""
                {"code":0,"data":{"data":{"Response":{"Data":{"Accounts":[{"PackageCode":"plan-2","CycleCapacitySizePrecise":"42.5","CycleCapacityRemainPrecise":"21.25","Kind":"plan_base","CycleEndTime":"2027-01-03T04:00:00Z"}]}}}}}
                """#)
            ]
        }
        steps += [
            Step(host: host, path: "/v2/plugin/auth/token/refresh", method: "POST",
                 headers: signed.merging(["X-Refresh-Token": "mock-refresh", "X-Auth-Refresh-Source": "plugin"]) { first, _ in first },
                 json: #"{"code":0,"data":{"access_token":"mock-rotated","refresh_token":"mock-new-refresh","expires_in":60}}"#)
        ]
        let transport = HTTPFixture(steps)
        let api = WorkBuddyQuotaAPI(transport: { try await transport.send($0) }, now: { baseTime }, pollInterval: .zero)
        let record = try await api.authorize(product) { page in
            let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
            check(page.host == host && page.path == "/login", "browser goes to product sign-in page")
            check(items.contains { $0.name == "version" } && items.contains { $0.name == "loginSessionId" }, "vendor browser parameters")
            return true
        }
        check(record.id == WorkBuddyAccountID(product: product, uid: "test-uid", enterpriseID: nil), "account from verified profile")
        check(record.credential.expiresAt == baseTime.addingTimeInterval(3600), "relative expiry")
        let quota = try await api.quota(for: record)
        check(quota.updatedAt == baseTime, "snapshot update time")
        if product == .domestic {
            check(quota.credit == WorkBuddyCredit(remaining: 0, limit: 20, used: 20), "explicit zero and no package double count")
            check(quota.prepaid == 2.25, "separate balance-only wallet")
            check(quota.resetsAt == Date(timeIntervalSince1970: 1_798_761_600), "vendor timezone is UTC+8")
            check(quota.creditsExpireAt == Date(timeIntervalSince1970: 1_798_848_000), "available package expiry")
        } else {
            check(quota.credit?.remaining == 21.25 && quota.credit?.limit == 42.5 && quota.resetsAt != nil, "international legacy quota")
        }
        let renewed = try await api.renew(record)
        check(renewed.refreshToken == "mock-new-refresh" && renewed.expiresAt == baseTime.addingTimeInterval(60), "rotating refresh contract")
        check(await transport.steps.isEmpty, "all expected requests were used")
    }
}

@MainActor
private func testAPIFailures() async throws {
    let record = account(.international, "api-test")
    let host = "www.workbuddy.ai"
    let headers = ["Authorization": "Bearer mock-access-1", "X-User-Id": "api-test"]
    let path = "/billing/meter/get-user-resource-summary"
    let transport = HTTPFixture([
        Step(host: host, path: path, method: "POST", headers: headers, status: 403, json: #"{"code":10085}"#),
        Step(host: host, path: path, method: "POST", headers: headers, status: 401, json: ""),
        Step(host: host, path: "/v2/plugin/auth/token/refresh", method: "POST", headers: headers,
             json: #"{"code":12153,"message":"invalid_grant"}"#),
        Step(host: host, path: path, method: "POST", headers: headers, json: #"{"code":0,"data":{"CreditGroups":[{"CycleTotalCapacity":true}],"Packages":[]}}"#),
        Step(host: host, path: "/billing/meter/get-user-resource", method: "POST", headers: headers, json: #"{"code":0,"data":{"Accounts":[]}}"#),
        Step(host: host, path: "/v2/plugin/auth/state", method: "POST", query: ["platform": "workbuddy-ai"],
             json: #"{"code":0,"data":{"state":"mock","authUrl":"https://www.workbuddy.ai.example.invalid/login"}}"#),
        Step(host: host, path: "/billing/meter/get-enterprise-user-usage", method: "POST",
             headers: headers.merging(["X-Enterprise-Id": "enterprise-2", "X-Tenant-Id": "enterprise-2"]) { first, _ in first },
             json: #"{"code":0,"data":{"credit":7,"limitNum":-1,"cycleResetTime":"2027-01-01 08:00:00"}}"#)
    ])
    let api = WorkBuddyQuotaAPI(transport: { try await transport.send($0) }, now: { baseTime })
    do { _ = try await api.quota(for: record); check(false, "403 should fail") } catch WorkBuddyQuotaIssue.upstream {}
    do { _ = try await api.quota(for: record); check(false, "401 should reject") } catch WorkBuddyQuotaIssue.needsAuthorization {}
    do { _ = try await api.renew(record); check(false, "invalid_grant should reject") } catch WorkBuddyQuotaIssue.needsAuthorization {}
    do { _ = try await api.quota(for: record); check(false, "no quota should fail") } catch WorkBuddyQuotaIssue.noQuota {}
    do {
        _ = try await api.authorize(.international) { _ in fatalError("untrusted browser URL") }
        check(false, "external authorization URL should reject")
    } catch WorkBuddyQuotaIssue.wrongProduct {}
    let quota = try await api.quota(for: account(.international, "api-test", enterprise: "enterprise-2"))
    check(quota.unlimited && quota.credit?.used == 7 && quota.credit?.limit == nil, "actual unlimited enterprise marker")
    check(await transport.steps.isEmpty, "no fallback for authorization or upstream errors")

    let rateLimitTransport = HTTPFixture([
        Step(host: host, path: path, method: "POST", headers: headers, status: 429, retryAfter: 240, json: "")
    ])
    let rateLimitAPI = WorkBuddyQuotaAPI(transport: { try await rateLimitTransport.send($0) }, now: { baseTime })
    do {
        _ = try await rateLimitAPI.quota(for: record)
        check(false, "WorkBuddy quota 429 should carry a retry time")
    } catch let rateLimit as WorkBuddyQuotaRateLimit {
        check(rateLimit.retryAt == baseTime.addingTimeInterval(240), "WorkBuddy Retry-After is bounded and retained")
    }

    let packageRateLimitTransport = HTTPFixture([
        Step(host: host, path: path, method: "POST", headers: headers, json: #"{"code":0,"data":{"SubscriptionPackageCode":"plan","CreditGroups":[{"Kind":"plan_base","CycleTotalCapacity":20,"CycleUsedCapacity":2}],"Packages":[{"PackageCode":"plan","CycleTotalCapacity":20,"CycleUsedCapacity":2}]}}"#),
        Step(host: host, path: "/billing/meter/get-user-resource-paid-packages", method: "POST", headers: headers,
             status: 429, retryAfter: 90, json: "")
    ])
    let packageRateLimitAPI = WorkBuddyQuotaAPI(transport: { try await packageRateLimitTransport.send($0) }, now: { baseTime })
    do {
        _ = try await packageRateLimitAPI.quota(for: record)
        check(false, "secondary WorkBuddy meter rate limit should not disappear")
    } catch let rateLimit as WorkBuddyQuotaRateLimit {
        check(rateLimit.retryAt == baseTime.addingTimeInterval(90), "secondary meter retry time reaches the account manager")
    }

    let crossProduct = HTTPFixture([
        Step(host: host, path: "/v2/plugin/auth/state", method: "POST", query: ["platform": "workbuddy-ai"],
             json: #"{"code":0,"data":{"state":"mock"}}"#),
        Step(host: host, path: "/v2/plugin/auth/token", method: "GET", query: ["state": "mock"],
             json: #"{"code":0,"data":{"accessToken":"synthetic","domain":"www.codebuddy.cn"}}"#)
    ])
    let crossAPI = WorkBuddyQuotaAPI(transport: { try await crossProduct.send($0) })
    do {
        _ = try await crossAPI.authorize(.international) { _ in true }
        check(false, "token for other product must be refused")
    } catch WorkBuddyQuotaIssue.wrongProduct {}
    check(await crossProduct.steps.isEmpty, "no profile request with a token for the other product")
}

/// The temporary fixture uses the same account payload as the Keychain adapter.
/// It never opens a real Keychain or depends on the logged-in macOS user.
private actor TemporaryVault: WorkBuddyQuotaVault {
    let url: URL
    var failUpdate: WorkBuddyAccountID?
    var requiresInteractiveRead = false
    private var loadModes: [Bool] = []
    private var mutationModes: [Bool] = []

    init(url: URL) { self.url = url }

    func load(allowInteraction: Bool) throws -> WorkBuddyAccountList {
        loadModes.append(allowInteraction)
        let rows = try loadRows()
        if requiresInteractiveRead && !allowInteraction {
            return WorkBuddyAccountList(accounts: [], unreadableCount: rows.count)
        }
        return WorkBuddyAccountList(accounts: Array(rows.values), unreadableCount: 0)
    }

    private func loadRows() throws -> [String: WorkBuddyAccount] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: WorkBuddyAccount].self, from: Data(contentsOf: url))
    }

    func insert(_ account: WorkBuddyAccount, allowInteraction: Bool) throws {
        mutationModes.append(allowInteraction)
        var rows = try loadRows()
        guard rows[account.id.storageKey] == nil else { throw WorkBuddyQuotaIssue.alreadyAdded }
        rows[account.id.storageKey] = account
        try save(rows)
    }

    func failNextUpdate(for id: WorkBuddyAccountID) { failUpdate = id }

    func update(_ account: WorkBuddyAccount, allowInteraction: Bool) throws {
        mutationModes.append(allowInteraction)
        if failUpdate == account.id { failUpdate = nil; throw WorkBuddyQuotaIssue.storage }
        var rows = try loadRows()
        guard rows[account.id.storageKey] != nil else { throw WorkBuddyQuotaIssue.storage }
        rows[account.id.storageKey] = account
        try save(rows)
    }

    func remove(_ id: WorkBuddyAccountID, allowInteraction: Bool) throws {
        mutationModes.append(allowInteraction)
        var rows = try loadRows()
        rows.removeValue(forKey: id.storageKey)
        try save(rows)
    }

    private func save(_ rows: [String: WorkBuddyAccount]) throws {
        try JSONEncoder().encode(rows).write(to: url, options: .atomic)
    }

    func setRequiresInteractiveRead(_ value: Bool) { requiresInteractiveRead = value }
    func observedLoadModes() -> [Bool] { loadModes }
    func observedMutationModes() -> [Bool] { mutationModes }
}

private actor QuotaFixture: WorkBuddyQuotaService {
    private var selected: WorkBuddyAccount?
    private var readings: [WorkBuddyAccountID: [Result<WorkBuddyQuota, WorkBuddyQuotaIssue>]] = [:]
    private var renewals: [WorkBuddyAccountID: Result<WorkBuddyCredential, WorkBuddyQuotaIssue>] = [:]
    private var requested: [WorkBuddyAccountID: [String]] = [:]
    private var renewed: [WorkBuddyAccountID: Int] = [:]
    private var held: Set<WorkBuddyAccountID> = []
    private var blocked: [WorkBuddyAccountID: CheckedContinuation<Void, Never>] = [:]

    func select(_ account: WorkBuddyAccount) { selected = account }
    func enqueue(_ result: Result<WorkBuddyQuota, WorkBuddyQuotaIssue>, for id: WorkBuddyAccountID) {
        readings[id, default: []].append(result)
    }
    func setRenewal(_ result: Result<WorkBuddyCredential, WorkBuddyQuotaIssue>, for id: WorkBuddyAccountID) { renewals[id] = result }
    func holdNextQuota(_ id: WorkBuddyAccountID) { held.insert(id) }
    func release(_ id: WorkBuddyAccountID) { held.remove(id); blocked.removeValue(forKey: id)?.resume() }
    func calls(_ id: WorkBuddyAccountID) -> [String] { requested[id, default: []] }
    func renewalCount(_ id: WorkBuddyAccountID) -> Int { renewed[id, default: 0] }

    func authorize(_ product: WorkBuddyProduct, openBrowser: @MainActor (URL) -> Bool) async throws -> WorkBuddyAccount {
        guard let selected else { throw WorkBuddyQuotaIssue.needsAuthorization }
        guard await openBrowser(URL(string: "https://workbuddy.invalid/fixture")!) else { throw WorkBuddyQuotaIssue.browserUnavailable }
        return selected
    }

    func renew(_ account: WorkBuddyAccount) throws -> WorkBuddyCredential {
        renewed[account.id, default: 0] += 1
        return try renewals[account.id, default: .failure(.needsAuthorization)].get()
    }

    func quota(for account: WorkBuddyAccount) async throws -> WorkBuddyQuota {
        requested[account.id, default: []].append(account.credential.accessToken)
        if held.remove(account.id) != nil { await withCheckedContinuation { blocked[account.id] = $0 } }
        guard var pending = readings[account.id], !pending.isEmpty else { throw WorkBuddyQuotaIssue.noQuota }
        let next = pending.removeFirst()
        readings[account.id] = pending
        return try next.get()
    }
}

private func credits(_ money: Double, at time: Date = baseTime) -> WorkBuddyQuota {
    WorkBuddyQuota(credit: WorkBuddyCredit(remaining: money, limit: 100, used: 100 - money), prepaid: nil, unlimited: false,
                   resetsAt: time.addingTimeInterval(3600), creditsExpireAt: nil, updatedAt: time)
}

@MainActor
private func record(_ model: WorkBuddyQuotaAccounts, _ id: WorkBuddyAccountID) -> WorkBuddyAccount {
    guard let account = model.accounts.first(where: { $0.id == id }) else { fatalError("No account for fixture ID") }
    return account
}

@MainActor
private func eventually(_ description: String, _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    check(false, description)
}

@MainActor
private func testRoster(_ directory: URL) async throws -> WorkBuddyQuotaAccounts {
    let old = directory.appendingPathComponent("legacy-workbuddy.json")
    let legacy = Data(#"{"legacyAccount":"synthetic"}"#.utf8)
    try legacy.write(to: old)
    let url = directory.appendingPathComponent("synthetic-roster.json")
    let vault = TemporaryVault(url: url)
    let fixture = QuotaFixture()
    let cn = account(.domestic, "shared")
    let team = account(.domestic, "shared", enterprise: "team")
    let ai = account(.international, "shared", version: 2)
    let secondAI = account(.international, "another")
    let accounts = [cn, team, ai, secondAI]
    let expectedIDs = Set(accounts.map(\.id))
    check(Set(accounts.map { $0.id.storageKey }).count == 4, "product, UID and team make independent stable keys")
    let model = WorkBuddyQuotaAccounts(vault: vault, service: fixture, now: { baseTime })
    await model.load()
    for (index, row) in accounts.enumerated() {
        await fixture.select(row)
        if row.id != secondAI.id { await fixture.enqueue(.success(credits(Double(index + 10))), for: row.id) }
        await model.authorize(row.id.product) { _ in true }
    }
    check(model.accounts.count == 4, "two accounts per product added")
    check(record(model, secondAI.id).quota == nil && record(model, secondAI.id).issue == .noQuota, "no fabricated zero")
    await fixture.select(account(.domestic, "shared", version: 2))
    await model.authorize(.domestic) { _ in true }
    check(model.notice == WorkBuddyQuotaIssue.alreadyAdded.message, "duplicate add requires explicit reauthorization")
    check(record(model, cn.id).credential == cn.credential, "duplicate add cannot replace the saved credential")

    let restarted = WorkBuddyQuotaAccounts(vault: TemporaryVault(url: url), service: fixture, now: { baseTime })
    await restarted.load()
    check(Set(restarted.accounts.map(\.id)) == expectedIDs && record(restarted, ai.id).quota?.credit?.remaining == 12,
          "both products' exact account IDs and the snapshot recover after restart")
    let savedCN = record(restarted, cn.id).quota
    let savedTeam = record(restarted, team.id).quota
    let newAIQuota = credits(0, at: baseTime.addingTimeInterval(10))
    await fixture.holdNextQuota(cn.id)
    await fixture.holdNextQuota(ai.id)
    await fixture.enqueue(.failure(.network), for: cn.id)
    await fixture.enqueue(.failure(.upstream), for: team.id)
    await fixture.enqueue(.success(newAIQuota), for: ai.id)
    let refreshing = Task { await restarted.refresh(cn.id) }
    try await eventually("single account started") { await fixture.calls(cn.id).count == 2 }
    let bulk = Task { await restarted.refreshAll() }
    try await eventually("team failure settles inside the batch while the other two accounts are held") {
        await fixture.calls(ai.id).count == 2 && record(restarted, team.id).issue == .upstream && !restarted.refreshing.contains(team.id)
    }
    await restarted.refresh(cn.id)
    await restarted.remove(cn.id)
    await restarted.refresh(ai.id)
    let repeatedBulk = Task { await restarted.refreshAll() }
    try? await Task.sleep(for: .milliseconds(20))
    check(await fixture.calls(cn.id) == [cn.credential.accessToken, cn.credential.accessToken] && restarted.refreshing.contains(cn.id),
          "bulk cannot duplicate an existing single refresh or remove its account")
    check(await fixture.calls(ai.id) == [ai.credential.accessToken, ai.credential.accessToken] && restarted.refreshing.contains(ai.id),
          "single or repeated full refresh cannot duplicate the queued AI account or use the other product's credential")
    check(await fixture.calls(team.id).count == 2 && record(restarted, team.id).quota == savedTeam,
          "a duplicate full refresh joins the existing batch and does not retry its completed failure")
    await fixture.release(ai.id)
    try await eventually("batch finishes while the earlier single refresh is still held") { !restarted.isRefreshingAll }
    await bulk.value
    await repeatedBulk.value
    await fixture.enqueue(.success(credits(22)), for: team.id)
    await fixture.enqueue(.success(newAIQuota), for: ai.id)
    await restarted.refreshAll()
    check(await fixture.calls(team.id).count == 3 && record(restarted, team.id).quota?.credit?.remaining == 22,
          "the next independent full refresh retries the prior completed failure")
    check(record(restarted, ai.id).quota == newAIQuota && record(restarted, ai.id).issue == nil && restarted.refreshing.contains(cn.id),
          "zero is persisted on the correct product with its new timestamp despite failures on the same UID")
    await fixture.release(cn.id)
    await refreshing.value
    check(record(restarted, cn.id).issue == .network && record(restarted, cn.id).quota == savedCN, "failure preserves its own previously read value")
    let afterBulk = WorkBuddyQuotaAccounts(vault: TemporaryVault(url: url), service: fixture, now: { baseTime })
    await afterBulk.load()
    check(record(afterBulk, cn.id).quota == savedCN && record(afterBulk, team.id).issue == nil
          && record(afterBulk, team.id).quota?.credit?.remaining == 22 && record(afterBulk, ai.id).quota == newAIQuota,
          "overlapping batch results persist without crossing product or team records")
    print("PASS: mixed bulk refresh preserves per-account snapshots and prevents duplicate requests")

    await fixture.enqueue(.failure(.needsAuthorization), for: cn.id)
    await restarted.refresh(cn.id)
    check(record(restarted, cn.id).issue == .needsAuthorization && record(restarted, cn.id).quota == savedCN, "expired sign-in preserves old value")
    let expiredRestart = WorkBuddyQuotaAccounts(vault: TemporaryVault(url: url), service: fixture, now: { baseTime })
    await expiredRestart.load()
    check(expiredRestart.issue(for: record(expiredRestart, cn.id)) == .needsAuthorization, "expired mark survives restart")
    await fixture.select(team)
    await restarted.authorize(.domestic, replacing: cn.id) { _ in true }
    check(restarted.notice == WorkBuddyQuotaIssue.wrongAccount.message && record(restarted, cn.id).credential == cn.credential, "wrong reauthorization account cannot write")
    let reauthorized = account(.domestic, "shared", version: 3)
    await fixture.select(reauthorized)
    await fixture.enqueue(.success(credits(60)), for: cn.id)
    await restarted.authorize(.domestic, replacing: cn.id) { _ in true }
    check(record(restarted, cn.id).issue == nil && record(restarted, cn.id).quota?.credit?.remaining == 60, "same account reauthorization recovers")

    await fixture.setRenewal(.success(account(.international, "shared", version: 4).credential), for: ai.id)
    await fixture.enqueue(.failure(.needsAuthorization), for: ai.id)
    await fixture.enqueue(.success(credits(30)), for: ai.id)
    await restarted.refresh(ai.id)
    check(await fixture.renewalCount(ai.id) == 1 && record(restarted, ai.id).quota?.credit?.remaining == 30, "401 renews and retries once")
    let working = WorkBuddyQuotaAccounts(vault: vault, service: fixture, now: { baseTime })
    await working.load()
    check(record(working, ai.id).credential.accessToken == "mock-access-4", "renewed token persists to its own account")
    await fixture.setRenewal(.success(account(.international, "shared", version: 5).credential), for: ai.id)
    await fixture.enqueue(.failure(.needsAuthorization), for: ai.id)
    await fixture.enqueue(.success(credits(40)), for: ai.id)
    await vault.failNextUpdate(for: ai.id)
    await working.refresh(ai.id)
    check(working.issue(for: record(working, ai.id)) == .storage, "veto more requests after a rotated credential write failure")
    await working.refresh(ai.id)
    check(await fixture.renewalCount(ai.id) == 2 && record(working, ai.id).quota?.credit?.remaining == 40, "retry persists rotation before the next request")
    check(await fixture.calls(ai.id).last == "mock-access-5", "the spent credential never gets used again")

    let later = WorkBuddyQuotaAccounts(vault: TemporaryVault(url: url), service: fixture, now: { baseTime.addingTimeInterval(3700) })
    await later.load()
    await fixture.setRenewal(.failure(.needsAuthorization), for: secondAI.id)
    let previousCalls = await fixture.calls(secondAI.id).count
    await later.refresh(secondAI.id)
    check(await fixture.calls(secondAI.id).count == previousCalls, "known expired access is not sent to billing")
    check(later.issue(for: record(later, secondAI.id)) == .needsAuthorization, "expired refresh leads to browser reauthorization")

    await working.remove(team.id)
    let last = WorkBuddyQuotaAccounts(vault: TemporaryVault(url: url), service: fixture, now: { baseTime })
    await last.load()
    check(Set(last.accounts.map(\.id)) == expectedIDs.subtracting([team.id]) && record(last, cn.id).quota?.credit?.remaining == 60,
          "reloading after removal keeps the exact other account IDs and their snapshots")
    let mutationModes = await vault.observedMutationModes()
    check(mutationModes.contains(true) && mutationModes.contains(false),
          "explicit account management may authorize Keychain access while quota writes stay non-interactive")
    let legacyAfter = try Data(contentsOf: old)
    check(legacyAfter == legacy, "legacy synthetic record bytes remain intact")
    return last
}

@MainActor
private func testPopoverAndFullRefreshOverlap(_ directory: URL) async throws {
    let vault = TemporaryVault(url: directory.appendingPathComponent("synthetic-overlap.json"))
    var stale = account(.domestic, "popover-stale")
    stale.quota = credits(5, at: baseTime.addingTimeInterval(-600))
    var fresh = account(.international, "bulk-fresh")
    fresh.quota = credits(8, at: baseTime.addingTimeInterval(-60))
    try await vault.insert(stale, allowInteraction: false)
    try await vault.insert(fresh, allowInteraction: false)

    let fixture = QuotaFixture()
    await fixture.enqueue(.success(credits(4)), for: stale.id)
    await fixture.enqueue(.success(credits(7)), for: fresh.id)
    await fixture.holdNextQuota(stale.id)
    let model = WorkBuddyQuotaAccounts(vault: vault, service: fixture, now: { baseTime })
    await model.load()

    let popoverRead = Task { await model.refreshMissingOrStale(olderThan: 300) }
    try await eventually("popover starts its stale account read") { await fixture.calls(stale.id).count == 1 }
    let fullRefresh = Task { await model.refreshAll() }
    try await eventually("full refresh covers a fresh account while the stale account is in flight") {
        await fixture.calls(fresh.id).count == 1 && !model.refreshing.contains(fresh.id)
    }
    await fullRefresh.value
    check(await fixture.calls(stale.id).count == 1 && model.refreshing.contains(stale.id),
          "a full refresh skips the account already being refreshed by the popover")
    check(await fixture.calls(fresh.id).count == 1 && record(model, fresh.id).quota?.credit?.remaining == 7,
          "the overlapping full refresh still reads each other configured account once")
    await fixture.release(stale.id)
    await popoverRead.value
    check(record(model, stale.id).quota?.credit?.remaining == 4 && !model.isRefreshingAll,
          "the popover read finishes and clears the shared refresh state")
    print("PASS: popover and full refresh overlap without dropping unstarted accounts or duplicating in-flight reads")
}

@MainActor
private func testExplicitKeychainRecovery(_ directory: URL) async throws {
    let vault = TemporaryVault(url: directory.appendingPathComponent("synthetic-recovery.json"))
    var row = account(.domestic, "recovery-fixture")
    row.quota = WorkBuddyQuota(
        credit: WorkBuddyCredit(remaining: 6, limit: 10, used: 4), prepaid: nil, unlimited: false,
        resetsAt: baseTime.addingTimeInterval(-60), creditsExpireAt: nil,
        updatedAt: baseTime.addingTimeInterval(-120)
    )
    try await vault.insert(row, allowInteraction: true)
    await vault.setRequiresInteractiveRead(true)
    let fixture = QuotaFixture()
    let model = WorkBuddyQuotaAccounts(vault: vault, service: fixture, now: { baseTime })
    await model.load()
    check(model.isLoaded && model.accounts.isEmpty && model.unreadableCount == 1,
          "background account loading records an inaccessible saved item without prompting")
    check(await vault.observedLoadModes() == [false], "ordinary account loading must disallow Keychain UI")
    await model.reloadWithUserInteraction()
    check(model.accounts.count == 1 && model.unreadableCount == 0,
          "the explicit management reload restores access to a retained account")
    check(model.isQuotaStale(model.accounts[0]), "a WorkBuddy snapshot past its reset is visibly stale")
    check(await vault.observedLoadModes() == [false, true],
          "only the explicit management reload may allow Keychain authorization")
    await fixture.holdNextQuota(row.id)
    let accountRefresh = Task { await model.refresh(row.id) }
    try await eventually("synthetic account refresh starts") { await fixture.calls(row.id).count == 1 }
    await model.reloadWithUserInteraction()
    check(await vault.observedLoadModes() == [false, true],
          "an explicit Keychain reload must wait while an account refresh is writing its snapshot")
    await fixture.release(row.id)
    await accountRefresh.value
}

@MainActor
private func testQuotaUI(_ model: WorkBuddyQuotaAccounts) {
    _ = NSApplication.shared
    let controller = WorkBuddyQuotaWindow(accounts: model)
    guard let window = controller.window, let root = window.contentView else { fatalError("No native window") }
    root.layoutSubtreeIfNeeded()
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let items = descendants(root)
    let labels = items.compactMap { ($0 as? NSTextField)?.stringValue }
    let buttons = items.compactMap { $0 as? NSButton }
    check(labels.contains("WorkBuddy 国内版") && labels.contains("WorkBuddy AI 国际版"), "native product groups")
    check(labels.contains("暂无额度数据") && labels.contains { $0.contains("更新于 ") && $0.contains("周期重置 ") }, "native missing data, update time and reset")
    check(buttons.contains { $0.title == "全部刷新" && $0.isEnabled }, "native bulk action")
    check(buttons.filter { $0.title == "添加账号…" }.count == 2 && buttons.filter { $0.title == "刷新" }.count == 3, "native product and row controls")
    check(!window.isVisible, "native view tested offscreen")
}

private func testLease(_ directory: URL) throws {
    let file = directory.appendingPathComponent("isolated.lock")
    var lease: WorkBuddyQuotaLease? = try WorkBuddyQuotaLease(url: file)
    check(lease != nil, "first lease")
    do { _ = try WorkBuddyQuotaLease(url: file); check(false, "second instance must be excluded") } catch WorkBuddyQuotaIssue.busy {}
    lease = nil
    _ = try WorkBuddyQuotaLease(url: file)
}

@main
struct WorkBuddyQuotaCheck {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoodBar-WorkBuddy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await testWireProtocol()
        print("PASS: WorkBuddy and WorkBuddy AI authorization, quota, time fields and renewal requests")
        try await testAPIFailures()
        print("PASS: missing data, route and authorization failures, enterprise meter")
        let model = try await testRoster(directory)
        print("PASS: roster persistence, identity isolation, overlap, failure recovery and legacy compatibility")
        try await testPopoverAndFullRefreshOverlap(directory)
        try await testExplicitKeychainRecovery(directory)
        print("PASS: non-interactive background reads and explicit Keychain recovery, expired WorkBuddy snapshots")
        testQuotaUI(model)
        try testLease(directory)
        print("PASS: offscreen native controls and exclusive local lease")
    }
}
