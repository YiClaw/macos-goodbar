import CryptoKit
import CoreFoundation
import Darwin
import Foundation

struct MagpieCodexWindow: Codable, Equatable, Sendable {
    let durationMinutes: Int
    let remainingPercent: Double
    let resetsAt: Date?
    let observedAt: Date

    func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(observedAt) > 60 || observedAt > now.addingTimeInterval(60)
    }
}

struct MagpieCodexAccount: Equatable, Sendable {
    let stableKey: String
    let displayName: String
    let user: String?
    let windows: [MagpieCodexWindow]
    let readAt: Date?
    let issue: String?

    var isStale: Bool { windows.count < 2 || windows.contains { $0.isStale() } }
    var needsRefresh: Bool {
        isStale || windows.contains { $0.resetsAt.map { $0 <= Date() } ?? false }
    }
}

struct MagpieRefreshResult: Sendable {
    var readings: [MagpieCodexAccount] = []
    var refreshedKeys: Set<String> = []
    var deferredKeys: Set<String> = []
    var failedKeys: Set<String> = []
}

protocol MagpieCodexQuotaSource: Sendable {
    func cachedCards() async throws -> [MagpieCodexAccount]
    func refreshAccounts(_ accounts: [MagpieCodexAccount]) async -> MagpieRefreshResult
}

enum MagpieCodexQuotaParser {
    static func parse(_ data: Data, now: Date = Date()) throws -> [MagpieCodexAccount] {
        let root = try JSONSerialization.jsonObject(with: data)
        guard let object = root as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else {
            throw AIToolReadError.invalidResponse
        }
        var accounts: [String: MagpieCodexAccount] = [:]
        for row in rows where (row["provider"] as? String)?.lowercased() == "codex" {
            guard let rawUser = row["user"] as? String else { continue }
            let user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty else { continue }
            let key = stableKey(user: user)
            let sourceReadAt = date(row["readAt"])
            let readAt = sourceReadAt.flatMap { $0 <= now.addingTimeInterval(300) ? $0 : nil }
            let parsedWindows = (row["windows"] as? [[String: Any]] ?? []).compactMap {
                parseWindow($0, readAt: readAt, now: now)
            }
            var windowsByDuration: [Int: MagpieCodexWindow] = [:]
            for (duration, values) in Dictionary(grouping: parsedWindows, by: \.durationMinutes) {
                guard let newestAt = values.map(\.observedAt).max() else { continue }
                let newest = values.filter { $0.observedAt == newestAt }
                if newest.count == 1, let window = newest.first {
                    windowsByDuration[duration] = window
                }
            }
            let windows = windowsByDuration.values.sorted { $0.durationMinutes < $1.durationMinutes }
            let account = MagpieCodexAccount(
                stableKey: key,
                displayName: maskedName(user),
                user: user,
                windows: windows,
                readAt: readAt,
                issue: (row["error"] as? String)?.isEmpty == false ? "读取未完成" : nil
            )
            if let previous = accounts[key] {
                accounts[key] = merge(previous, account)
            } else {
                accounts[key] = account
            }
        }
        return accounts.values.sorted { $0.stableKey < $1.stableKey }
    }

    static func stableKey(user: String) -> String {
        let bytes = Data(("codex\n" + user.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func merge(_ old: MagpieCodexAccount, _ new: MagpieCodexAccount) -> MagpieCodexAccount {
        var windows: [Int: MagpieCodexWindow] = [:]
        for window in old.windows {
            if (windows[window.durationMinutes]?.observedAt ?? .distantPast) <= window.observedAt {
                windows[window.durationMinutes] = window
            }
        }
        for window in new.windows {
            if let previous = windows[window.durationMinutes], previous.observedAt > window.observedAt { continue }
            windows[window.durationMinutes] = window
        }
        return MagpieCodexAccount(
            stableKey: new.stableKey, displayName: new.displayName, user: new.user,
            windows: windows.values.sorted { $0.durationMinutes < $1.durationMinutes },
            readAt: maxDate(old.readAt, new.readAt), issue: new.issue ?? old.issue
        )
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (left?, right?): return max(left, right)
        case let (left?, nil): return left
        case let (nil, right?): return right
        case (nil, nil): return nil
        }
    }

    private static func parseWindow(_ value: [String: Any], readAt: Date?, now: Date) -> MagpieCodexWindow? {
        guard let name = value["name"] as? String,
              let used = value["used"] as? NSNumber,
              CFGetTypeID(used) != CFBooleanGetTypeID(),
              used.doubleValue.isFinite, (0...100).contains(used.doubleValue) else { return nil }
        let duration: Int
        switch name.lowercased() {
        case "5 hours": duration = 300
        case "7 days": duration = 10_080
        default: return nil
        }
        guard let timestamp = readAt else { return nil }
        return MagpieCodexWindow(
            durationMinutes: duration,
            remainingPercent: 100 - used.doubleValue,
            resetsAt: date(value["resetsAt"]),
            observedAt: timestamp
        )
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private static func maskedName(_ user: String) -> String {
        "Codex 账号 · \(stableKey(user: user).prefix(6).uppercased())"
    }
}

actor MagpieCodexQuotaClient: MagpieCodexQuotaSource {
    private static let cardsPath = "/v1/magpie/quotas/cards"
    private static let refreshPath = "/v1/magpie/quotas/refresh"
    private var inFlightGET: Task<[MagpieCodexAccount], Error>?
    private var refreshTasks: [String: Task<MagpieCodexAccount?, Error>] = [:]
    private var refreshStarted: [String: Date] = [:]
    private let transport: (@Sendable (String, String) async throws -> Data)?

    init(transport: (@Sendable (String, String) async throws -> Data)? = nil) {
        self.transport = transport
    }

    func cachedCards() async throws -> [MagpieCodexAccount] {
        if let inFlightGET { return try await inFlightGET.value }
        let task = Task { try await self.requestCards() }
        inFlightGET = task
        defer { inFlightGET = nil }
        return try await task.value
    }

    func refreshAccount(_ account: MagpieCodexAccount) async throws -> MagpieCodexAccount? {
        guard let user = account.user, !user.isEmpty else { throw AIToolReadError.invalidResponse }
        if let task = refreshTasks[account.stableKey] { return try await task.value }
        if let started = refreshStarted[account.stableKey], Date().timeIntervalSince(started) < 30 {
            return nil
        }
        refreshStarted[account.stableKey] = Date()
        let task = Task { try await self.postRefresh(user: user, stableKey: account.stableKey) }
        refreshTasks[account.stableKey] = task
        defer { refreshTasks[account.stableKey] = nil }
        return try await task.value
    }

    func refreshAccounts(_ accounts: [MagpieCodexAccount]) async -> MagpieRefreshResult {
        var result = MagpieRefreshResult()
        guard !accounts.isEmpty else { return result }
        guard let activeCards = try? await cachedCards() else {
            result.failedKeys = Set(accounts.map(\.stableKey))
            return result
        }
        let active = Dictionary(uniqueKeysWithValues: activeCards.map { ($0.stableKey, $0) })
        for account in accounts {
            guard let current = active[account.stableKey], let user = current.user, !user.isEmpty else {
                result.failedKeys.insert(account.stableKey)
                continue
            }
            do {
                if let refreshed = try await refreshAccount(current) {
                    result.readings.append(refreshed)
                    result.refreshedKeys.insert(account.stableKey)
                } else {
                    result.readings.append(current)
                    result.deferredKeys.insert(account.stableKey)
                }
            } catch {
                result.failedKeys.insert(account.stableKey)
            }
        }
        return result
    }

    private func requestCards() async throws -> [MagpieCodexAccount] {
        let data = try await request(method: "GET", path: Self.cardsPath)
        return try MagpieCodexQuotaParser.parse(data)
    }

    private func postRefresh(user: String, stableKey: String) async throws -> MagpieCodexAccount? {
        let encodedUser = Self.queryEncode(user)
        let path = Self.refreshPath + "?provider=codex&user=" + encodedUser
        let data = try await request(method: "POST", path: path)
        guard let refreshed = try MagpieCodexQuotaParser.parse(data).first(where: { $0.stableKey == stableKey }) else {
            throw AIToolReadError.invalidResponse
        }
        return refreshed
    }

    private func request(method: String, path: String) async throws -> Data {
        if let transport { return try await transport(method, path) }
        return try await loopbackRequest(method: method, path: path)
    }

    private static func queryEncode(_ value: String) -> String {
        let unreserved = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let allowed = Set(unreserved)
        return value.utf8.map { byte in
            allowed.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }.joined()
    }

    private func loopbackRequest(method: String, path: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let timeout: TimeInterval = method == "POST" ? 32 : 4
                    continuation.resume(returning: try Self.performLoopbackRequest(
                        method: method, path: path, timeout: timeout
                    ))
                } catch {
                    continuation.resume(throwing: AIToolReadError.networkUnavailable)
                }
            }
        }
    }

    private static func performLoopbackRequest(method: String, path: String, timeout: TimeInterval) throws -> Data {
        guard path == cardsPath || path.hasPrefix(refreshPath + "?"),
              !path.contains("\r"), !path.contains("\n") else {
            throw AIToolReadError.invalidResponse
        }
        let deadline = Date().addingTimeInterval(timeout)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AIToolReadError.networkUnavailable }
        defer { _ = close(descriptor) }
        var noSignal: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        try updateTimeout(descriptor, option: SO_RCVTIMEO, deadline: deadline)
        try updateTimeout(descriptor, option: SO_SNDTIMEO, deadline: deadline)

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(3425).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw AIToolReadError.networkUnavailable }

        let request = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:3425\r\nAccept: application/json\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        let requestBytes = Array(request.utf8)
        var sent = 0
        while sent < requestBytes.count {
            try updateTimeout(descriptor, option: SO_SNDTIMEO, deadline: deadline)
            let written = requestBytes.withUnsafeBytes { buffer in
                send(descriptor, buffer.baseAddress!.advanced(by: sent), requestBytes.count - sent, 0)
            }
            guard written > 0 else { throw AIToolReadError.networkUnavailable }
            sent += written
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            try updateTimeout(descriptor, option: SO_RCVTIMEO, deadline: deadline)
            let count = recv(descriptor, &chunk, chunk.count, 0)
            if count == 0 { break }
            guard count > 0, response.count + count <= 1_572_864 else {
                throw AIToolReadError.networkUnavailable
            }
            response.append(contentsOf: chunk.prefix(count))
        }
        return try parseHTTPResponse(response)
    }

    static func parseHTTPResponse(_ response: Data) throws -> Data {
        guard let headerEnd = response.range(of: Data([13, 10, 13, 10]))?.lowerBound else {
            throw AIToolReadError.invalidResponse
        }
        guard let headers = String(data: response[..<headerEnd], encoding: .isoLatin1) else {
            throw AIToolReadError.invalidResponse
        }
        let lines = headers.components(separatedBy: "\r\n")
        let statusParts = lines.first?.split(separator: " ") ?? []
        guard statusParts.count >= 2, statusParts[1] == "200" else {
            throw AIToolReadError.networkUnavailable
        }
        let bodyStart = response.distance(from: response.startIndex, to: headerEnd) + 4
        let body = response.subdata(in: bodyStart..<response.count)
        let headerMap = Dictionary(lines.dropFirst().compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(),
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { first, _ in first })
        let decodedBody: Data
        if headerMap["transfer-encoding"]?.lowercased().contains("chunked") == true {
            guard let decoded = decodeChunked(body), decoded.count <= 1_048_576 else {
                throw AIToolReadError.invalidResponse
            }
            decodedBody = decoded
        } else {
            let expectedLength = headerMap["content-length"].flatMap(Int.init)
            if let expectedLength {
                guard expectedLength >= 0, expectedLength <= 1_048_576, body.count >= expectedLength else {
                    throw AIToolReadError.invalidResponse
                }
                decodedBody = body.prefix(expectedLength)
            } else {
                decodedBody = body
            }
        }
        guard !decodedBody.isEmpty, decodedBody.count <= 1_048_576 else {
            throw AIToolReadError.invalidResponse
        }
        return decodedBody
    }

    private static func decodeChunked(_ data: Data) -> Data? {
        var output = Data()
        var offset = 0
        while offset < data.count {
            guard let lineEnd = data[offset...].range(of: Data([13, 10]))?.lowerBound,
                  let line = String(data: data[offset..<lineEnd], encoding: .ascii),
                  let size = Int(line.split(separator: ";").first ?? "", radix: 16) else { return nil }
            offset = data.distance(from: data.startIndex, to: lineEnd) + 2
            if size == 0 { return output }
            guard size > 0, size <= 1_048_576, offset + size + 2 <= data.count else { return nil }
            output.append(data.subdata(in: offset..<(offset + size)))
            offset += size
            guard data[offset] == 13, data[offset + 1] == 10 else { return nil }
            offset += 2
        }
        return nil
    }

    private static func updateTimeout(_ descriptor: Int32, option: Int32, deadline: Date) throws {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw AIToolReadError.networkUnavailable }
        let wholeSeconds = Int(remaining)
        var timeout = timeval(tv_sec: wholeSeconds,
                              tv_usec: Int32((remaining - Double(wholeSeconds)) * 1_000_000))
        guard setsockopt(descriptor, SOL_SOCKET, option, &timeout,
                         socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw AIToolReadError.networkUnavailable
        }
    }
}
