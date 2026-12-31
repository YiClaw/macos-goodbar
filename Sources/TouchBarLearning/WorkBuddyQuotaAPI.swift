import CoreFoundation
import Foundation

struct WorkBuddyHTTPResponse: Sendable {
    let status: Int
    let data: Data
    let retryAfter: TimeInterval?

    init(status: Int, data: Data, retryAfter: TimeInterval? = nil) {
        self.status = status
        self.data = data
        self.retryAfter = retryAfter
    }
}

private final class WorkBuddyNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct WorkBuddyQuotaAPI: WorkBuddyQuotaService {
    typealias Transport = @Sendable (URLRequest) async throws -> WorkBuddyHTTPResponse
    private let transport: Transport
    private let now: @Sendable () -> Date
    private let pollInterval: Duration
    private let authorizationTimeout: Duration

    init(transport: @escaping Transport, now: @escaping @Sendable () -> Date = { Date() },
         pollInterval: Duration = .seconds(2), authorizationTimeout: Duration = .seconds(300)) {
        self.transport = transport
        self.now = now
        self.pollInterval = pollInterval
        self.authorizationTimeout = authorizationTimeout
    }

    static func live() -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 16
        let session = URLSession(configuration: config, delegate: WorkBuddyNoRedirects(), delegateQueue: nil)
        return Self { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw WorkBuddyQuotaIssue.invalidResponse }
            return WorkBuddyHTTPResponse(status: http.statusCode, data: data,
                                         retryAfter: Self.retryDelay(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
        }
    }

    private static func retryDelay(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 { return min(seconds, 86_400) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        guard let date = formatter.date(from: value) else { return nil }
        return min(max(0, date.timeIntervalSince(now)), 86_400)
    }

    func authorize(_ product: WorkBuddyProduct, openBrowser: @MainActor (URL) -> Bool) async throws -> WorkBuddyAccount {
        let site = Site(product)
        let unsigned = ["X-No-Authorization": "true", "X-No-User-Id": "true",
                        "X-No-Enterprise-Id": "true", "X-No-Department-Info": "true"]
        do {
            let start = try await call(site, host: site.authHost, path: "/v2/plugin/auth/state",
                                       query: [URLQueryItem(name: "platform", value: product.rawValue)],
                                       headers: unsigned, body: [:])
            guard let state = start.string("state"), !state.isEmpty else { throw WorkBuddyQuotaIssue.invalidResponse }
            let query = [URLQueryItem(name: "state", value: state)]
            let page = try site.authorizationURL(start.string("authUrl", "auth_url", "url"), query: query)
            try Task.checkCancellation()
            guard await openBrowser(page) else { throw WorkBuddyQuotaIssue.browserUnavailable }

            let deadline = ContinuousClock.now.advanced(by: authorizationTimeout)
            let tokens = try await poll(site, path: "/v2/plugin/auth/token", query: query, headers: unsigned,
                                        pendingCode: 11217, deadline: deadline) { $0.string("accessToken", "access_token") != nil }
            var credential = try makeCredential(tokens, site: site)
            let profile = try await poll(site, path: "/v2/plugin/login/account", query: query,
                                         headers: ["Authorization": "Bearer \(credential.accessToken)", "X-Domain": credential.domain,
                                                   "X-No-User-Id": "true", "X-No-Enterprise-Id": "true"],
                                         pendingCode: 12151, deadline: deadline) { !$0.fields.isEmpty }
            if let reported = profile.string("domain") {
                let profileDomain = try site.domain(reported)
                if tokens.string("domain") == nil { credential.domain = profileDomain }
            }
            guard let uid = profile.identifier("uid", "userId", "user_id") else { throw WorkBuddyQuotaIssue.invalidResponse }
            let enterprise = profile.identifier("enterpriseId", "enterprise_id") ?? tokens.identifier("enterpriseId", "enterprise_id")
            let team = profile.string("enterpriseName", "enterprise_name")
            if enterprise == nil, team != nil || ["ultimate", "exclusive"].contains(profile.string("type") ?? "") {
                throw WorkBuddyQuotaIssue.invalidResponse
            }
            let id = WorkBuddyAccountID(product: product, uid: uid, enterpriseID: enterprise)
            let name = profile.string("nickname", "email") ?? "账号 \(uid)"
            let displayName = team.map { "\(name) · \($0)" } ?? name
            return WorkBuddyAccount(id: id, name: String(displayName.prefix(160)), credential: credential)
        } catch let rejected as Rejected {
            throw rejected.issue
        }
    }

    func renew(_ account: WorkBuddyAccount) async throws -> WorkBuddyCredential {
        let site = Site(account.id.product)
        let previous = account.credential
        guard let token = previous.refreshToken, Self.validHeader(token),
              previous.refreshExpiresAt.map({ $0 > now() }) != false else { throw WorkBuddyQuotaIssue.needsAuthorization }
        var headers = try authenticatedHeaders(site, account: account)
        headers["X-Refresh-Token"] = token
        headers["X-Auth-Refresh-Source"] = "plugin"
        do {
            let reply = try await call(site, host: site.authHost, path: "/v2/plugin/auth/token/refresh", headers: headers, body: [:])
            if let uid = reply.identifier("uid", "userId", "user_id"), uid != account.id.uid {
                throw WorkBuddyQuotaIssue.wrongAccount
            }
            if let enterprise = reply.identifier("enterpriseId", "enterprise_id"), enterprise != account.id.enterpriseID {
                throw WorkBuddyQuotaIssue.wrongAccount
            }
            return try makeCredential(reply, site: site, previous: previous)
        } catch let rejected as Rejected {
            throw rejected.issue
        }
    }

    func quota(for account: WorkBuddyAccount) async throws -> WorkBuddyQuota {
        let site = Site(account.id.product)
        let headers = try authenticatedHeaders(site, account: account)
        let host = site.billingHost(for: account.credential.domain)
        do {
            if account.id.enterpriseID != nil {
                let response = try await meter(site, host: host, suffix: "get-enterprise-user-usage", headers: headers, body: [:])
                return try response.enterpriseQuota(at: now())
            }

            let summary: WorkBuddyJSON?
            do {
                summary = try await meter(site, host: host, suffix: "get-user-resource-summary", headers: headers, body: [:])
            } catch let rejected as Rejected where rejected.isMissing {
                summary = nil
            }
            let measuredAt = now()
            if let summary, let snapshot = summary.personalQuota(at: measuredAt) {
                guard snapshot.resetsAt == nil || snapshot.creditsExpireAt == nil else { return snapshot }
                // Keep the summary's amounts and use package lists only to fill in dates.
                var details = try await packageDetails(site, host: host, headers: headers,
                                                       codes: summary.packageCodes, time: measuredAt)
                if details.isEmpty {
                    do {
                        details = [try await legacyResources(site, host: host, headers: headers, time: measuredAt)]
                    } catch let rateLimit as WorkBuddyQuotaRateLimit {
                        throw rateLimit
                    } catch {}
                }
                try Task.checkCancellation()
                return summary.personalQuota(at: measuredAt, details: details) ?? snapshot
            }
            let legacy = try await legacyResources(site, host: host, headers: headers, time: measuredAt)
            guard let snapshot = legacy.personalQuota(at: now()) else { throw WorkBuddyQuotaIssue.noQuota }
            return snapshot
        } catch let rejected as Rejected {
            throw rejected.issue
        }
    }

    private func packageDetails(_ site: Site, host: String, headers: [String: String],
                                codes: [String], time: Date) async throws -> [WorkBuddyJSON] {
        guard !codes.isEmpty else { return [] }
        let day = WorkBuddyJSON.vendorTime(time).prefix(10)
        let common: [String: Any] = ["PageNumber": 1, "PageSize": 200, "Status": [0, 3], "PackageCodes": codes]
        var paid = common
        paid["NeedRenewInfo"] = true
        var free = common
        free["SlicePeriodStartTime"] = "\(day) 00:00:00"
        free["SlicePeriodEndTime"] = "\(day) 23:59:59"
        var details: [WorkBuddyJSON] = []
        do {
            let list = try await meter(site, host: host, suffix: "get-user-resource-paid-packages", headers: headers, body: paid)
            if list.hasPackages { details.append(list) }
        } catch let rateLimit as WorkBuddyQuotaRateLimit { throw rateLimit }
        catch {}
        do {
            let list = try await meter(site, host: host, suffix: "get-user-resource-free-packages", headers: headers, body: free)
            if list.hasPackages { details.append(list) }
        } catch let rateLimit as WorkBuddyQuotaRateLimit { throw rateLimit }
        catch {}
        return details
    }

    private func legacyResources(_ site: Site, host: String, headers: [String: String], time: Date) async throws -> WorkBuddyJSON {
        let windowEnd = time.addingTimeInterval(36_900 * 86_400)
        let body: [String: Any] = ["PageNumber": 1, "PageSize": 100, "ProductCode": "p_tcaca", "Status": [0, 3],
                                   "PackageEndTimeRangeBegin": WorkBuddyJSON.vendorTime(time),
                                   "PackageEndTimeRangeEnd": WorkBuddyJSON.vendorTime(windowEnd)]
        return try await meter(site, host: host, suffix: "get-user-resource", headers: headers, body: body)
    }

    private func makeCredential(_ value: WorkBuddyJSON, site: Site, previous: WorkBuddyCredential? = nil) throws -> WorkBuddyCredential {
        guard let access = value.string("accessToken", "access_token"), Self.validHeader(access) else {
            throw WorkBuddyQuotaIssue.invalidResponse
        }
        if let type = value.string("tokenType", "token_type"), type.caseInsensitiveCompare("Bearer") != .orderedSame {
            throw WorkBuddyQuotaIssue.invalidResponse
        }
        let newRefresh = value.string("refreshToken", "refresh_token")
        if let newRefresh, !Self.validHeader(newRefresh) { throw WorkBuddyQuotaIssue.invalidResponse }
        let refresh = newRefresh ?? previous?.refreshToken
        let time = now()
        let expires = value.date("expiresAt", "expires_at") ?? value.after(time, "expiresIn", "expires_in")
        let refreshExpires = value.date("refreshExpiresAt", "refresh_expires_at")
            ?? value.after(time, "refreshExpiresIn", "refresh_expires_in")
            ?? (refresh == previous?.refreshToken ? previous?.refreshExpiresAt : nil)
        return WorkBuddyCredential(accessToken: access, refreshToken: refresh, expiresAt: expires,
                                   refreshExpiresAt: refreshExpires, domain: try site.domain(value.string("domain") ?? previous?.domain))
    }

    private func authenticatedHeaders(_ site: Site, account: WorkBuddyAccount) throws -> [String: String] {
        guard Self.validHeader(account.credential.accessToken), Self.validHeader(account.id.uid),
              account.id.enterpriseID.map(Self.validHeader) != false else { throw WorkBuddyQuotaIssue.needsAuthorization }
        var headers = ["Authorization": "Bearer \(account.credential.accessToken)", "X-User-Id": account.id.uid,
                       "X-Domain": try site.domain(account.credential.domain), "X-Product": "SaaS", "X-IDE-Type": "WorkBuddy"]
        if let enterprise = account.id.enterpriseID {
            headers["X-Enterprise-Id"] = enterprise
            headers["X-Tenant-Id"] = enterprise
        }
        return headers
    }

    private func poll(_ site: Site, path: String, query: [URLQueryItem], headers: [String: String],
                      pendingCode: Int, deadline: ContinuousClock.Instant,
                      ready: (WorkBuddyJSON) -> Bool) async throws -> WorkBuddyJSON {
        var networkFailures = 0
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                let value = try await call(site, host: site.authHost, path: path, query: query, headers: headers)
                if ready(value), ContinuousClock.now < deadline { return value }
                networkFailures = 0
            } catch let rejected as Rejected where rejected.code == pendingCode || rejected.status == 429 {
                networkFailures = 0
            } catch WorkBuddyQuotaIssue.network {
                networkFailures += 1
                if networkFailures == 3 { throw WorkBuddyQuotaIssue.network }
            }
            try await Task.sleep(for: pollInterval)
        }
        throw WorkBuddyQuotaIssue.authorizationTimeout
    }

    private func meter(_ site: Site, host: String, suffix: String, headers: [String: String],
                       body: [String: Any]) async throws -> WorkBuddyJSON {
        let origin = "https://\(host)"
        var billingHeaders = headers
        billingHeaders["Accept-Language"] = site.product == .domestic ? "zh-CN" : "en"
        billingHeaders["X-Client-Platform"] = "web"
        billingHeaders["Origin"] = origin
        billingHeaders["Referer"] = origin + "/profile/plans-usage"
        let path = "/billing/meter/\(suffix)"
        do {
            return try await call(site, host: host, path: path, headers: billingHeaders, body: body)
        } catch let rejected as Rejected where rejected.isMissing {
            return try await call(site, host: host, path: "/v2" + path, headers: billingHeaders, body: body)
        }
    }

    private func call(_ site: Site, host: String, path: String, query: [URLQueryItem] = [],
                      headers: [String: String], body: [String: Any]? = nil) async throws -> WorkBuddyJSON {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        if !query.isEmpty {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            components.percentEncodedQueryItems = query.map { item in
                URLQueryItem(name: item.name, value: item.value?.addingPercentEncoding(withAllowedCharacters: allowed))
            }
        }
        guard site.allows(host), let url = components.url else { throw WorkBuddyQuotaIssue.wrongProduct }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkBuddy/\(site.clientVersion)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        let response: WorkBuddyHTTPResponse
        do {
            try Task.checkCancellation()
            response = try await transport(request)
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw error as? WorkBuddyQuotaIssue ?? .network
        }
        if response.status == 429 && path.contains("/billing/meter/") {
            throw WorkBuddyQuotaRateLimit(retryAt: now().addingTimeInterval(max(1, response.retryAfter ?? 60)))
        }
        let fields = response.data.count <= 2_097_152 ? (try? JSONSerialization.jsonObject(with: response.data)) as? [String: Any] : nil
        let envelope = WorkBuddyJSON(fields: fields ?? [:])
        let inner = envelope.object("data")
        let code = envelope.integer("code") ?? inner?.integer("code")
        if !(200..<300).contains(response.status) || (code != nil && code != 0 && code != 200) {
            let messages = [envelope.string("error"), envelope.string("message", "msg"),
                            inner?.string("error", "message", "msg"), envelope.object("error")?.string("code", "message")]
            let invalidGrant = messages.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains("invalid_grant") }
            throw Rejected(status: response.status, code: code, invalidGrant: invalidGrant)
        }
        guard fields != nil else { throw WorkBuddyQuotaIssue.invalidResponse }
        if envelope.boolean("ok", "success") == false || inner?.boolean("ok", "success") == false {
            throw WorkBuddyQuotaIssue.upstream
        }
        return inner?.object("data") ?? inner ?? envelope
    }

    fileprivate static func validHeader(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 32_768 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private struct Rejected: Error {
        let status: Int
        let code: Int?
        let invalidGrant: Bool

        var isMissing: Bool { (status == 404 && code != 10085) || ((200..<300).contains(status) && code == 404) }
        var issue: WorkBuddyQuotaIssue {
            if code == 10085 { return .upstream }
            if invalidGrant || status == 401 || code == 401 { return .needsAuthorization }
            return .upstream
        }
    }

    private struct Site {
        let product: WorkBuddyProduct

        init(_ product: WorkBuddyProduct) { self.product = product }

        var authHost: String { product == .domestic ? "www.codebuddy.cn" : "www.workbuddy.ai" }
        var clientVersion: String { product == .domestic ? "5.13.2" : "5.12.5" }

        func allows(_ host: String) -> Bool {
            switch product {
            case .domestic:
                return ["codebuddy.cn", "www.codebuddy.cn", "workbuddy.cn", "www.workbuddy.cn", "copilot.tencent.com"].contains(host)
            case .international:
                return ["workbuddy.ai", "www.workbuddy.ai"].contains(host)
            }
        }

        func domain(_ reported: String?) throws -> String {
            guard let host = reported?.lowercased() else { return authHost }
            guard allows(host) else { throw WorkBuddyQuotaIssue.wrongProduct }
            return host
        }

        func billingHost(for domain: String) -> String {
            if product == .domestic {
                if domain == "workbuddy.cn" || domain == "www.workbuddy.cn" { return "www.workbuddy.cn" }
                if domain == "copilot.tencent.com" { return domain }
            }
            return authHost
        }

        func authorizationURL(_ supplied: String?, query: [URLQueryItem]) throws -> URL {
            var page: URLComponents
            if let supplied {
                guard let parsed = URLComponents(string: supplied) else { throw WorkBuddyQuotaIssue.invalidResponse }
                page = parsed
            } else {
                page = URLComponents()
                page.scheme = "https"
                page.host = authHost
                page.path = "/login"
                page.queryItems = query
            }
            guard page.scheme?.lowercased() == "https", let host = page.host?.lowercased(), allows(host),
                  page.port == nil || page.port == 443, page.user == nil, page.password == nil else {
                throw WorkBuddyQuotaIssue.wrongProduct
            }
            var items = (page.queryItems ?? []).filter { $0.name != "version" && $0.name != "loginSessionId" }
            items.append(URLQueryItem(name: "version", value: clientVersion))
            items.append(URLQueryItem(name: "loginSessionId", value: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()))
            page.queryItems = items
            guard let url = page.url else { throw WorkBuddyQuotaIssue.invalidResponse }
            return url
        }
    }
}

private struct WorkBuddyJSON {
    let fields: [String: Any]

    private func text(_ key: String) -> String? {
        guard let string = fields[key] as? String else { return nil }
        let clean = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    func string(_ keys: String...) -> String? { keys.lazy.compactMap(text).first }

    func identifier(_ keys: String...) -> String? {
        for key in keys {
            let value = text(key) ?? numberObject(key)?.stringValue
            if let value, value.utf8.count <= 256, WorkBuddyQuotaAPI.validHeader(value) { return value }
        }
        return nil
    }

    func object(_ key: String) -> Self? { (fields[key] as? [String: Any]).map { Self(fields: $0) } }

    private func array(_ keys: String...) -> [Self]? {
        for key in keys {
            if let rows = fields[key] as? [[String: Any]] { return rows.map { Self(fields: $0) } }
        }
        return nil
    }

    func boolean(_ keys: String...) -> Bool? {
        for key in keys {
            if let flag = fields[key] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() { return flag.boolValue }
        }
        return nil
    }

    private func numberObject(_ key: String) -> NSNumber? {
        guard let value = fields[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value
    }

    private func number(_ key: String) -> Double? {
        let value = text(key).flatMap(Double.init) ?? numberObject(key)?.doubleValue
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    func integer(_ key: String) -> Int? { number(key).flatMap(Int.init(exactly:)) }

    private func nonnegative(_ keys: String...) -> Double? { keys.lazy.compactMap(number).first { $0 >= 0 } }

    func date(_ keys: String...) -> Date? {
        for key in keys {
            if let numeric = number(key), numeric > 0, numeric < 100_000_000_000_000 {
                return Date(timeIntervalSince1970: numeric >= 10_000_000_000 ? numeric / 1000 : numeric)
            }
            if let text = text(key) {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = iso.date(from: text) { return date }
                iso.formatOptions = [.withInternetDateTime]
                if let date = iso.date(from: text) ?? Self.vendorFormatter().date(from: text) { return date }
            }
        }
        return nil
    }

    func after(_ time: Date, _ keys: String...) -> Date? {
        guard let seconds = keys.lazy.compactMap(number).first, (0...315_576_000).contains(seconds) else { return nil }
        return time.addingTimeInterval(seconds)
    }

    static func vendorTime(_ date: Date) -> String { vendorFormatter().string(from: date) }

    private static func vendorFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    private var resource: Self { object("Response")?.object("Data") ?? self }

    private var packages: [Self] {
        resource.array("Packages", "packages", "Accounts", "accounts") ?? []
    }

    var hasPackages: Bool { !packages.isEmpty }

    var packageCodes: [String] {
        var codes = Set(packages.compactMap { $0.string("PackageCode", "packageCode") })
        if let subscription = resource.string("SubscriptionPackageCode", "subscriptionPackageCode") { codes.insert(subscription) }
        return codes.sorted()
    }

    func personalQuota(at time: Date, details: [Self] = []) -> WorkBuddyQuota? {
        let packages = self.packages
        let groups = resource.array("CreditGroups", "creditGroups") ?? []
        let groupCredit = groups.compactMap(\.credit)
        let packageCredit = packages.compactMap(\.credit)
        let accounted = groupCredit.isEmpty ? packageCredit : groupCredit
        let metered = accounted.filter { $0.limit != nil || $0.used != nil }
        let balanceOnly = accounted.filter { $0.limit == nil && $0.used == nil }
        let packageBalances = packageCredit.filter { $0.limit == nil && $0.used == nil }
        let wallet = balanceOnly.isEmpty ? packageBalances : balanceOnly
        let credit = Self.aggregate(metered) ?? (metered.isEmpty ? Self.aggregate(wallet) : nil) ?? resource.credit
        let prepaid = metered.isEmpty ? nil : Self.aggregate(wallet)?.remaining
        guard credit != nil || prepaid != nil else { return nil }

        let dates = packages + details.flatMap(\.packages)
        let expires = dates.compactMap { package -> Date? in
            guard let remaining = package.credit?.remaining, remaining > 0 else { return nil }
            return package.date("DeductionEndTime", "deductionEndTime", "ExpiredTime", "expiredTime")
        }.filter { $0 > time }.min()
        let subscription = resource.string("SubscriptionPackageCode", "subscriptionPackageCode")
        let planDates = dates.filter { package in
            if let subscription { return package.string("PackageCode", "packageCode") == subscription }
            return package.string("Kind", "kind") == "plan_base"
        }
        let baseGroups = groups.filter { $0.string("Kind", "kind") == "plan_base" }
        let reset = resource.date("CycleResetTime", "cycleResetTime", "ResetsAt", "resetsAt")
            ?? (baseGroups + planDates).compactMap { $0.date("CycleEndTime", "cycleEndTime", "CycleResetTime", "cycleResetTime") }
                .filter { $0 > time }.min()
        return WorkBuddyQuota(credit: credit, prepaid: prepaid, unlimited: false, resetsAt: reset,
                              creditsExpireAt: expires, updatedAt: time)
    }

    func enterpriseQuota(at time: Date) throws -> WorkBuddyQuota {
        let data = resource
        let limit = data.number("limitNum") ?? data.number("limit_num")
        let used = data.nonnegative("credit", "used_num")
        let reset = data.date("cycleResetTime", "CycleResetTime")
        if limit == -1 {
            let credit = used.map { WorkBuddyCredit(remaining: nil, limit: nil, used: $0) }
            return WorkBuddyQuota(credit: credit, prepaid: nil, unlimited: true, resetsAt: reset, creditsExpireAt: nil, updatedAt: time)
        }
        guard let limit, limit >= 0 else { throw WorkBuddyQuotaIssue.noQuota }
        let credit = WorkBuddyCredit(remaining: used.map { max(0, limit - $0) }, limit: limit, used: used)
        return WorkBuddyQuota(credit: credit, prepaid: nil, unlimited: false, resetsAt: reset, creditsExpireAt: nil, updatedAt: time)
    }

    private var credit: WorkBuddyCredit? {
        let values = rawCredit
        let slice = array("SlicePeriodUsageDetails", "slicePeriodUsageDetails")?.first?.rawCredit
        let limit = values.limit ?? slice?.limit
        let used = values.used ?? slice?.used
        let remaining = values.remaining ?? slice?.remaining
        guard limit != nil || used != nil || remaining != nil else { return nil }
        let available = remaining ?? limit.flatMap { limit in used.map { max(0, limit - $0) } }
        let capacity = limit ?? remaining.flatMap { remaining in used.map { remaining + $0 } }.flatMap { $0.isFinite ? $0 : nil }
        let consumed = used ?? limit.flatMap { limit in remaining.map { max(0, limit - $0) } }
        return WorkBuddyCredit(remaining: available, limit: capacity, used: consumed)
    }

    private var rawCredit: WorkBuddyCredit {
        WorkBuddyCredit(
            remaining: nonnegative("CycleCapacityRemainPrecise", "CycleRemainCapacity", "CycleCapacityRemain", "CapacityRemainPrecise",
                                   "CapacityRemain", "SlicePeriodCapacityRemainPrecise", "SlicePeriodCapacityRemain"),
            limit: nonnegative("CycleCapacitySizePrecise", "CycleTotalCapacity", "CycleCapacitySize", "CapacitySizePrecise",
                               "CapacitySize", "SlicePeriodCapacitySizePrecise", "SlicePeriodCapacitySize"),
            used: nonnegative("CycleCapacityUsedPrecise", "CycleUsedCapacity", "CycleCapacityUsed", "CapacityUsedPrecise",
                              "CapacityUsed", "SlicePeriodCapacityUsedPrecise", "SlicePeriodCapacityUsed")
        )
    }

    private static func aggregate(_ credits: [WorkBuddyCredit]) -> WorkBuddyCredit? {
        guard !credits.isEmpty else { return nil }
        func sum(_ key: KeyPath<WorkBuddyCredit, Double?>) -> Double? {
            let values = credits.compactMap { $0[keyPath: key] }
            let total = values.reduce(0, +)
            return credits.count == values.count && total.isFinite ? total : nil
        }
        let credit = WorkBuddyCredit(remaining: sum(\.remaining), limit: sum(\.limit), used: sum(\.used))
        return credit.remaining != nil || credit.limit != nil || credit.used != nil ? credit : nil
    }
}
