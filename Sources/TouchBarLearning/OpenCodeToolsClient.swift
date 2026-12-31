import CoreFoundation
import Foundation

struct OpenCodeHTTPResponse: Sendable {
    let status: Int
    let data: Data
    let retryAfter: TimeInterval?

    init(status: Int, data: Data, retryAfter: TimeInterval? = nil) {
        self.status = status
        self.data = data
        self.retryAfter = retryAfter
    }
}

struct OpenCodeToolsClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> OpenCodeHTTPResponse

    private static let goUsageURL = URL(string: "https://opencode.ai/inference/go/v1/usage")!
    private static let maxUsageOutput = 32 * 1024

    private let transport: Transport

    init(transport: @escaping Transport) { self.transport = transport }

    static func live() -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 16
        let session = URLSession(configuration: config, delegate: OpenCodeNoRedirects(), delegateQueue: nil)
        return Self { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIToolReadError.invalidResponse }
            return OpenCodeHTTPResponse(status: http.statusCode, data: data,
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

    func readGoQuota(apiKey: String) async throws -> [AIToolQuotaWindow] {
        guard Self.validAPIKey(apiKey) else { throw AIToolReadError.needsAuthorization }
        var request = URLRequest(url: Self.goUsageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let response: OpenCodeHTTPResponse
        do {
            response = try await transport(request)
        } catch let issue as AIToolReadError {
            throw issue
        } catch let error as URLError where error.code == .timedOut {
            throw AIToolReadError.timedOut
        } catch {
            throw AIToolReadError.unavailable
        }
        if response.status == 401 { throw AIToolReadError.needsAuthorization }
        if response.status == 403 { throw AIToolReadError.unsupported }
        if response.status == 429 {
            throw AIToolReadError.rateLimited(Date().addingTimeInterval(max(1, response.retryAfter ?? 60)))
        }
        guard (200..<300).contains(response.status) else { throw AIToolReadError.failed }
        guard response.data.count <= Self.maxUsageOutput else { throw AIToolReadError.invalidResponse }
        return try Self.decodeQuota(response.data)
    }

    private static func date(_ value: Any?) throws -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { throw AIToolReadError.invalidResponse }
            let seconds = number.doubleValue
            guard seconds.isFinite, seconds >= 0 else { throw AIToolReadError.invalidResponse }
            return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        }
        guard let text = value as? String else { throw AIToolReadError.invalidResponse }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: text) { return parsed }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        guard let parsed = plain.date(from: text) else { throw AIToolReadError.invalidResponse }
        return parsed
    }

    private static func decodeQuota(_ data: Data) throws -> [AIToolQuotaWindow] {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) }
        catch { throw AIToolReadError.invalidResponse }
        guard let object = root as? [String: Any], let usage = object["usage"] as? [String: Any] else {
            throw AIToolReadError.invalidResponse
        }
        let windows: [(String, String)] = [("rolling", "5 小时"), ("weekly", "每周"), ("monthly", "每月")]
        return try windows.map { key, label in
            guard let meter = usage[key] as? [String: Any],
                  let status = meter["status"] as? String,
                  status == "ok" || status == "rate-limited",
                  let number = meter["percent"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...100).contains(number.doubleValue) else {
                throw AIToolReadError.invalidResponse
            }
            let resetsAt: Date?
            if let raw = meter["resetsAt"] { resetsAt = try date(raw) }
            else { resetsAt = nil }
            return AIToolQuotaWindow(label: label, remainingPercent: 100 - number.doubleValue, resetsAt: resetsAt)
        }
    }

    private static func validAPIKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return key.unicodeScalars.allSatisfy { $0.value >= 33 && $0.value <= 126 }
    }
}

private final class OpenCodeNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
