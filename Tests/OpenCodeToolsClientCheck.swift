import Foundation

private func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard condition else { fatalError("FAIL line \(line): \(message)") }
}

private actor HTTPFixture {
    private let status: Int
    private let data: Data
    private let failure: URLError?
    private let retryAfter: TimeInterval?
    private var lastRequest: URLRequest?

    init(status: Int = 200, body: String = "", failure: URLError? = nil, retryAfter: TimeInterval? = nil) {
        self.status = status
        self.data = Data(body.utf8)
        self.failure = failure
        self.retryAfter = retryAfter
    }

    func send(_ request: URLRequest) throws -> OpenCodeHTTPResponse {
        lastRequest = request
        if let failure { throw failure }
        return OpenCodeHTTPResponse(status: status, data: data, retryAfter: retryAfter)
    }

    func request() -> URLRequest? { lastRequest }
}

private func client(fixture: HTTPFixture = HTTPFixture()) -> OpenCodeToolsClient {
    OpenCodeToolsClient { request in
        try await fixture.send(request)
    }
}

private func expect(_ issue: AIToolReadError, from operation: () async throws -> Void, line: UInt = #line) async {
    do {
        try await operation()
        check(false, "expected \(issue)", line: line)
    } catch let actual as AIToolReadError {
        check(actual == issue, "expected \(issue), got \(actual)", line: line)
    } catch {
        check(false, "unexpected error \(error)", line: line)
    }
}

@main
private struct OpenCodeToolsClientCheck {
    static func main() async throws {
        try await testQuota()
        print("OpenCode tools client fixture checks passed")
    }

    private static func testQuota() async throws {
        let payload = #"""
            {"usage":{
              "rolling":{"status":"ok","percent":30,"resetsAt":"2026-12-26T05:00:00.000Z"},
              "weekly":{"status":"rate-limited","percent":100,"resetsAt":"2026-12-28T00:00:00Z"},
              "monthly":{"status":"ok","percent":50,"resetsAt":"2027-01-01T00:00:00Z"}
            }}
            """#
        let fixture = HTTPFixture(body: payload)
        let api = client(fixture: fixture)
        let windows = try await api.readGoQuota(apiKey: "fixture_go_key")
        check(windows.map(\.label) == ["5 小时", "每周", "每月"], "documented three Go meters returned")
        check(windows.map(\.remainingPercent) == [70, 0, 50], "used percent is converted to remaining percent")
        check(windows[1].resetsAt == ISO8601DateFormatter().date(from: "2026-12-28T00:00:00Z"), "weekly reset parses")
        if let request = await fixture.request() {
            check(request.url?.absoluteString == "https://opencode.ai/inference/go/v1/usage", "Go requests use the fixed official HTTPS endpoint")
            check(request.httpMethod == "GET" && request.cachePolicy == .reloadIgnoringLocalCacheData, "usage call is a cache-bypassed GET")
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture_go_key", "only the supplied Go key is authorized")
            check(request.value(forHTTPHeaderField: "Cookie") == nil && request.url?.user == nil && request.url?.password == nil,
                  "request carries no ambient cookie or URL credential")
        } else { check(false, "quota transport received request") }

        await expect(.needsAuthorization) { _ = try await api.readGoQuota(apiKey: "") }
        let invalidKey = client(fixture: HTTPFixture())
        await expect(.needsAuthorization) { _ = try await invalidKey.readGoQuota(apiKey: "key\r\nInjected: yes") }
        let unauthorized = client(fixture: HTTPFixture(status: 401, body: "{}"))
        await expect(.needsAuthorization) { _ = try await unauthorized.readGoQuota(apiKey: "fixture") }
        let forbidden = client(fixture: HTTPFixture(status: 403, body: #"{"type":"error"}"#))
        await expect(.unsupported) { _ = try await forbidden.readGoQuota(apiKey: "fixture") }
        let throttled = client(fixture: HTTPFixture(status: 429, retryAfter: 180))
        do {
            _ = try await throttled.readGoQuota(apiKey: "fixture")
            check(false, "rate limit should expose retry time")
        } catch AIToolReadError.rateLimited(let retryAt) {
            check(retryAt.map { $0 > Date().addingTimeInterval(120) && $0 < Date().addingTimeInterval(240) } == true,
                  "OpenCode Retry-After should become a bounded cooldown date")
        }
        let serverError = client(fixture: HTTPFixture(status: 503))
        await expect(.failed) { _ = try await serverError.readGoQuota(apiKey: "fixture") }
        let networkFailure = client(fixture: HTTPFixture(failure: URLError(.notConnectedToInternet)))
        await expect(.unavailable) { _ = try await networkFailure.readGoQuota(apiKey: "fixture") }
        let timeout = client(fixture: HTTPFixture(failure: URLError(.timedOut)))
        await expect(.timedOut) { _ = try await timeout.readGoQuota(apiKey: "fixture") }
        let malformed = client(fixture: HTTPFixture(body: #"{"usage":{"rolling":{"status":"ok","percent":1}}}"#))
        await expect(.invalidResponse) { _ = try await malformed.readGoQuota(apiKey: "fixture") }
        let outOfRange = client(fixture: HTTPFixture(body: #"{"usage":{"rolling":{"status":"ok","percent":110},"weekly":{"status":"ok","percent":0},"monthly":{"status":"ok","percent":0}}}"#))
        await expect(.invalidResponse) { _ = try await outOfRange.readGoQuota(apiKey: "fixture") }
    }
}
