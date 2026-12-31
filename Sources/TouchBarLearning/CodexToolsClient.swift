import Darwin
import CFNetwork
import Foundation

struct CodexToolsClient: Sendable {
    typealias RequestHandler = @Sendable (CodexToolsRequest) async throws -> Data

    private let perform: RequestHandler

    init(perform: @escaping RequestHandler) {
        self.perform = perform
    }

    static func live() -> Self {
        Self { request in
            try await CodexAppServerTransport.live(request)
        }
    }

    func readRateLimits() async throws -> CodexQuotaReading {
        let data = try await perform(.rateLimitsRead)
        let response: CodexRPCEnvelope<CodexRateLimitsResult> = try decode(data)
        guard let result = response.result else { throw AIToolReadError.invalidResponse }

        let bucket: CodexRateLimitBucket?
        if let codex = result.rateLimitsByLimitId?["codex"] {
            guard codex.limitId == nil || codex.limitId == "codex" else {
                throw AIToolReadError.invalidResponse
            }
            bucket = codex
        } else if result.rateLimits?.limitId == "codex" {
            bucket = result.rateLimits
        } else {
            return CodexQuotaReading(accountID: Self.nonEmpty(result.accountId), windows: [])
        }

        guard let bucket else {
            return CodexQuotaReading(accountID: Self.nonEmpty(result.accountId), windows: [])
        }
        var windows: [AIToolQuotaWindow] = []
        for window in [bucket.primary, bucket.secondary] {
            guard let window, let usedPercent = window.usedPercent else { continue }
            guard usedPercent.isFinite, (0...100).contains(usedPercent) else {
                throw AIToolReadError.invalidResponse
            }
            let duration = window.windowDurationMins
            let reset = window.resetsAt.flatMap { value -> Date? in
                guard value.isFinite else { return nil }
                return Date(timeIntervalSince1970: value)
            }
            windows.append(AIToolQuotaWindow(
                label: Self.windowLabel(duration),
                remainingPercent: 100 - usedPercent,
                resetsAt: reset,
                windowDurationMinutes: duration
            ))
        }
        let supportedDurations = windows.compactMap(\.windowDurationMinutes)
            .filter { $0 == 300 || $0 == 10_080 }
        guard Set(supportedDurations).count == supportedDurations.count else {
            throw AIToolReadError.invalidResponse
        }
        return CodexQuotaReading(accountID: Self.nonEmpty(result.accountId), windows: windows)
    }

    private func decode<Result: Decodable>(_ data: Data) throws -> CodexRPCEnvelope<Result> {
        do {
            let response = try JSONDecoder().decode(CodexRPCEnvelope<Result>.self, from: data)
            if let error = response.error { throw error.readError }
            guard response.id == 1 else { throw AIToolReadError.invalidResponse }
            return response
        } catch let error as AIToolReadError {
            throw error
        } catch {
            throw AIToolReadError.invalidResponse
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private static func windowLabel(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "周期时长未知" }
        if minutes == 300 { return "5小时" }
        if minutes == 10_080 { return "7天" }
        if minutes.isMultiple(of: 1_440) { return "\(minutes / 1_440)天" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)小时" }
        return "\(minutes)分钟"
    }
}

enum CodexToolsRequest: Equatable, Sendable {
    case rateLimitsRead

    fileprivate var method: String { "account/rateLimits/read" }

    fileprivate var params: [String: Any] { [:] }
}

enum CodexAppServerTransport {
    private static let timeout: TimeInterval = 12
    private static let maximumOutputBytes = 1_048_576

    static func live(_ request: CodexToolsRequest) async throws -> Data {
        guard let executable = CodexCLIResolver.resolve() else { throw AIToolReadError.unavailable }
        return try await Task.detached(priority: .utility) {
            let proxyConfigured = CodexSystemProxyConfiguration.isConfigured()
            let featureSupported = proxyConfigured
                ? await CodexSystemProxyFeatureProbe.shared.supportsSystemProxy(executableURL: executable)
                : false
            let useSystemProxy = shouldEnableSystemProxy(
                systemProxyConfigured: proxyConfigured, featureSupported: featureSupported
            )
            return try run(executableURL: executable, request: request, timeout: timeout,
                           maximumOutputBytes: maximumOutputBytes, enableSystemProxy: useSystemProxy)
        }.value
    }

    static func run(executableURL: URL, request: CodexToolsRequest,
                    timeout: TimeInterval = timeout,
                    maximumOutputBytes: Int = maximumOutputBytes,
                    homeDirectory: URL? = nil,
                    environment: [String: String] = ProcessInfo.processInfo.environment,
                    enableSystemProxy: Bool = false) throws -> Data {
        var sockets: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw AIToolReadError.failed
        }
        defer { for descriptor in sockets where descriptor >= 0 { _ = close(descriptor) } }
        var noSignal: Int32 = 1
        guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                         socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw AIToolReadError.failed
        }
        for descriptor in sockets { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw AIToolReadError.failed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let requestedHome = homeDirectory?.path ?? environment["HOME"] ?? NSHomeDirectory()
        let home = requestedHome.hasPrefix("/") ? requestedHome : NSHomeDirectory()
        guard posix_spawn_file_actions_adddup2(&actions, sockets[1], STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, sockets[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addclose(&actions, sockets[0]) == 0,
              posix_spawn_file_actions_addclose(&actions, sockets[1]) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, home) == 0 else {
            throw AIToolReadError.failed
        }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw AIToolReadError.failed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw AIToolReadError.failed
        }

        let arguments = appServerArguments(executableURL: executableURL, enableSystemProxy: enableSystemProxy)
        var argv = arguments.map { strdup($0) } + [nil]
        let childEnvironment = safeEnvironment(home: home, executableURL: executableURL, source: environment)
        var envp = childEnvironment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executableURL.path, &actions, &attributes, &argv, &envp)
        guard spawnResult == 0 else { throw AIToolReadError.unavailable }
        _ = close(sockets[1])
        sockets[1] = -1
        defer { terminate(pid) }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, timeout)
        var remainingOutput = max(1, maximumOutputBytes)
        let initialize = message(method: "initialize", id: 0, params: [
            "clientInfo": ["name": "goodbar", "title": "GoodBar", "version": "1.0"]
        ])
        try writeLine(initialize, to: sockets[0], deadline: deadline)
        _ = try readResponse(from: sockets[0], expectedID: 0, deadline: deadline,
                             remainingOutput: &remainingOutput)
        try writeLine(message(method: "initialized"), to: sockets[0], deadline: deadline)
        let requestData = message(method: request.method, id: 1, params: request.params)
        try writeLine(requestData, to: sockets[0], deadline: deadline)
        return try readResponse(from: sockets[0], expectedID: 1, deadline: deadline,
                                remainingOutput: &remainingOutput)
    }

    static func appServerArguments(executableURL: URL, enableSystemProxy: Bool) -> [String] {
        let prefix = enableSystemProxy ? [executableURL.path, "--enable", "respect_system_proxy"] : [executableURL.path]
        return prefix + ["app-server", "--listen", "stdio://"]
    }

    static func shouldEnableSystemProxy(systemProxyConfigured: Bool, featureSupported: Bool) -> Bool {
        systemProxyConfigured && featureSupported
    }

    static func featureListSystemProxySupport(executableURL: URL,
                                              timeout: TimeInterval = 2,
                                              maximumOutputBytes: Int = 32_768,
                                              homeDirectory: URL? = nil,
                                              environment: [String: String] = ProcessInfo.processInfo.environment) -> CodexSystemProxyFeatureSupport {
        var sockets: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return .temporarilyUnavailable }
        defer { for descriptor in sockets where descriptor >= 0 { _ = close(descriptor) } }
        for descriptor in sockets { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return .temporarilyUnavailable }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let requestedHome = homeDirectory?.path ?? environment["HOME"] ?? NSHomeDirectory()
        let home = requestedHome.hasPrefix("/") ? requestedHome : NSHomeDirectory()
        guard posix_spawn_file_actions_adddup2(&actions, sockets[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addclose(&actions, sockets[0]) == 0,
              posix_spawn_file_actions_addclose(&actions, sockets[1]) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, home) == 0 else { return .temporarilyUnavailable }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return .temporarilyUnavailable }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else { return .temporarilyUnavailable }

        let arguments = [executableURL.path, "features", "list"]
        var argv = arguments.map { strdup($0) } + [nil]
        let childEnvironment = safeEnvironment(home: home, executableURL: executableURL, source: environment)
        var envp = childEnvironment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        guard posix_spawn(&pid, executableURL.path, &actions, &attributes, &argv, &envp) == 0 else {
            return .temporarilyUnavailable
        }
        _ = close(sockets[1])
        sockets[1] = -1
        defer { if pid > 0 { terminate(pid) } }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, timeout)
        var output = Data()
        var sawEOF = false
        var childStatus: Int32 = 0
        while ProcessInfo.processInfo.systemUptime < deadline {
            if sawEOF {
                let waited = waitpid(pid, &childStatus, WNOHANG)
                if waited == pid {
                    pid = 0
                    break
                }
                if waited < 0 && errno != EINTR { return .temporarilyUnavailable }
                usleep(10_000)
                continue
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            var item = pollfd(fd: sockets[0], events: Int16(POLLIN | POLLHUP), revents: 0)
            let result = poll(&item, 1, Int32(min(100, max(1, remaining * 1_000))))
            if result < 0 {
                if errno == EINTR { continue }
                return .temporarilyUnavailable
            }
            if result == 0 { continue }
            var bytes = [UInt8](repeating: 0, count: 4_096)
            let count = Darwin.read(sockets[0], &bytes, bytes.count)
            if count > 0 {
                guard output.count + count <= maximumOutputBytes else { return .temporarilyUnavailable }
                output.append(contentsOf: bytes.prefix(count))
                continue
            }
            if count == 0 { sawEOF = true; continue }
            if errno == EINTR || errno == EAGAIN { continue }
            return .temporarilyUnavailable
        }
        guard pid == 0, childStatus == 0,
              let text = String(data: output, encoding: .utf8) else { return .temporarilyUnavailable }
        let listed = text.split(whereSeparator: \.isNewline).contains { line in
            let firstToken = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace).first
            return firstToken == "respect_system_proxy"
        }
        return listed ? .supported : .unsupported
    }

    private static func safeEnvironment(home: String, executableURL: URL,
                                        source: [String: String]) -> [String: String] {
        var environment = [
            "HOME": home,
            "PATH": [executableURL.deletingLastPathComponent().path, "/opt/homebrew/bin",
                     "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":"),
            "TERM": "dumb",
            "NO_COLOR": "1"
        ]
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "XDG_CONFIG_HOME", "XDG_DATA_HOME"] {
            if let value = source[key], !value.isEmpty { environment[key] = value }
        }
        if let codeHome = source["CODEX_HOME"], codeHome.hasPrefix("/"), !codeHome.isEmpty {
            environment["CODEX_HOME"] = codeHome
        }
        return environment
    }

    private static func message(method: String, id: Int? = nil,
                                params: [String: Any]? = nil) -> Data {
        var object: [String: Any] = ["method": method]
        if let params { object["params"] = params }
        if let id { object["id"] = id }
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func writeLine(_ data: Data, to descriptor: Int32, deadline: TimeInterval) throws {
        guard !data.isEmpty else { throw AIToolReadError.invalidResponse }
        let bytes = Array(data) + [10]
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                try waitFor(descriptor, events: Int16(POLLOUT), deadline: deadline)
            } else {
                throw AIToolReadError.failed
            }
        }
    }

    private static func readResponse(from descriptor: Int32, expectedID: Int,
                                     deadline: TimeInterval, remainingOutput: inout Int) throws -> Data {
        var pending = Data()
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else { throw AIToolReadError.timedOut }
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(min(100, max(1, (deadline - now) * 1_000)))
            let pollResult = poll(&pollDescriptor, 1, milliseconds)
            if pollResult < 0 {
                if errno == EINTR { continue }
                throw AIToolReadError.failed
            }
            if pollResult == 0 { continue }
            if pollDescriptor.revents & Int16(POLLIN) == 0 {
                throw AIToolReadError.failed
            }

            var bytes = [UInt8](repeating: 0, count: 8_192)
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw AIToolReadError.failed
            }
            if count == 0 { throw AIToolReadError.failed }
            remainingOutput -= count
            guard remainingOutput >= 0 else { throw AIToolReadError.invalidResponse }
            pending.append(contentsOf: bytes.prefix(count))
            guard pending.count <= min(262_144, max(1, remainingOutput)) else {
                throw AIToolReadError.invalidResponse
            }

            while let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                guard !line.isEmpty else { throw AIToolReadError.invalidResponse }
                let probe: CodexRPCProbe
                do { probe = try JSONDecoder().decode(CodexRPCProbe.self, from: line) }
                catch { throw AIToolReadError.invalidResponse }
                guard let id = probe.id else { continue }
                guard probe.method == nil, id == expectedID else { throw AIToolReadError.invalidResponse }
                if let error = probe.error { throw error.readError }
                guard probe.hasResult else { throw AIToolReadError.invalidResponse }
                return line
            }
        }
    }

    private static func waitFor(_ descriptor: Int32, events: Int16,
                                deadline: TimeInterval) throws {
        let now = ProcessInfo.processInfo.systemUptime
        guard now < deadline else { throw AIToolReadError.timedOut }
        var item = pollfd(fd: descriptor, events: events, revents: 0)
        let result = poll(&item, 1, Int32(min(100, max(1, (deadline - now) * 1_000))))
        if result < 0 && errno != EINTR { throw AIToolReadError.failed }
        if result == 0 { throw AIToolReadError.timedOut }
        guard item.revents & events != 0 else { throw AIToolReadError.failed }
    }

    private static func terminate(_ pid: pid_t) {
        _ = kill(-pid, SIGTERM)
        for _ in 0..<20 {
            var information = siginfo_t()
            if waitid(P_PID, id_t(pid), &information, WEXITED | WNOHANG | WNOWAIT) == 0,
               information.si_pid == pid { break }
            usleep(10_000)
        }
        _ = kill(-pid, SIGKILL)
        var status: Int32 = 0
        for _ in 0..<50 {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result < 0 && errno != EINTR) { return }
            usleep(10_000)
        }
        DispatchQueue.global(qos: .utility).async {
            var finalStatus: Int32 = 0
            while waitpid(pid, &finalStatus, 0) < 0 && errno == EINTR {}
        }
    }
}

enum CodexSystemProxyFeatureSupport: Equatable, Sendable {
    case supported, unsupported, temporarilyUnavailable
}

enum CodexSystemProxyConfiguration {
    static func isConfigured() -> Bool {
        guard let unmanaged = CFNetworkCopySystemProxySettings() else { return false }
        let settings = unmanaged.takeRetainedValue() as NSDictionary
        return isConfigured(settings: settings as? [String: Any] ?? [:])
    }

    static func isConfigured(settings: [String: Any]) -> Bool {
        let enabledKeys = [
            kCFNetworkProxiesHTTPEnable,
            kCFNetworkProxiesHTTPSEnable,
            kCFNetworkProxiesSOCKSEnable,
            kCFNetworkProxiesProxyAutoConfigEnable,
            kCFNetworkProxiesProxyAutoDiscoveryEnable,
        ]
        return enabledKeys.contains { key in
            (settings[key as String] as? NSNumber)?.boolValue == true
        }
    }
}

actor CodexSystemProxyFeatureProbe {
    static let shared = CodexSystemProxyFeatureProbe()

    private var cachedSupport: [String: Bool] = [:]

    func supportsSystemProxy(executableURL: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: executableURL.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        let key = "\(executableURL.standardizedFileURL.path):\(modified):\(size)"
        if let cached = cachedSupport[key] { return cached }
        switch CodexAppServerTransport.featureListSystemProxySupport(executableURL: executableURL) {
        case .supported:
            cachedSupport[key] = true
            return true
        case .unsupported:
            cachedSupport[key] = false
            return false
        case .temporarilyUnavailable:
            return false
        }
    }
}

enum CodexCLIResolver {
    static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath,
                                                    isDirectory: true)) -> URL? {
        let configuredHome = environment["HOME"] ?? NSHomeDirectory()
        let home = configuredHome.hasPrefix("/") ? configuredHome : NSHomeDirectory()
        var candidates: [URL] = []
        if let path = environment["PATH"] {
            for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
                guard directory.hasPrefix("/") else { continue }
                candidates.append(URL(fileURLWithPath: String(directory), isDirectory: true)
                    .appendingPathComponent("codex", isDirectory: false))
            }
        }
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        candidates.append(contentsOf: [
            homeURL.appendingPathComponent(".local/bin/codex"),
            homeURL.appendingPathComponent(".npm-global/bin/codex"),
            homeURL.appendingPathComponent(".bun/bin/codex"),
            homeURL.appendingPathComponent(".volta/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex"),
            URL(fileURLWithPath: "/usr/bin/codex"),
            URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex")
        ])

        let currentPath = currentDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let currentPrefix = currentPath.hasSuffix("/") ? currentPath : currentPath + "/"
        var seen = Set<String>()
        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            let resolved = standardized.resolvingSymlinksInPath()
            guard standardized.path.hasPrefix("/"), seen.insert(resolved.path).inserted,
                  standardized.path != currentPath, !standardized.path.hasPrefix(currentPrefix),
                  resolved.path != currentPath, !resolved.path.hasPrefix(currentPrefix),
                  FileManager.default.isExecutableFile(atPath: standardized.path) else { continue }
            return standardized
        }
        return nil
    }
}

private struct CodexRPCEnvelope<Result: Decodable>: Decodable {
    let id: Int?
    let result: Result?
    let error: CodexRPCError?
}

private struct CodexRPCProbe: Decodable {
    let id: Int?
    let method: String?
    let error: CodexRPCError?
    let hasResult: Bool

    private enum CodingKeys: String, CodingKey { case id, method, error, result }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(Int.self, forKey: .id)
        method = try values.decodeIfPresent(String.self, forKey: .method)
        error = try values.decodeIfPresent(CodexRPCError.self, forKey: .error)
        if values.contains(.result) {
            hasResult = try !values.decodeNil(forKey: .result)
        } else {
            hasResult = false
        }
    }
}

private struct CodexRPCError: Decodable, Error {
    let code: Int
    let message: String?

    var readError: AIToolReadError {
        if code == -32601 { return .unsupported }
        let summary = message?.lowercased() ?? ""
        if code == 401 || code == 403 || summary.contains("unauthorized") || summary.contains("not authenticated")
            || summary.contains("authentication required") || summary.contains("login required")
            || summary.contains("not logged in") {
            return .needsAuthorization
        }
        if code == 429 || summary.contains("too many requests") || summary.contains("rate limit exceeded")
            || summary.contains("rate-limit exceeded") || summary.contains("rate limited") {
            return .rateLimited(nil)
        }
        if summary.contains("failed to fetch") || summary.contains("error sending request")
            || summary.contains("network send") || summary.contains("network connect")
            || summary.contains("failed to connect") || summary.contains("connection timed out") {
            return .networkUnavailable
        }
        return .failed
    }
}

private struct CodexRateLimitsResult: Decodable {
    let accountId: String?
    let rateLimits: CodexRateLimitBucket?
    let rateLimitsByLimitId: [String: CodexRateLimitBucket]?
}

private struct CodexRateLimitBucket: Decodable {
    let limitId: String?
    let primary: CodexRateWindow?
    let secondary: CodexRateWindow?
}

private struct CodexRateWindow: Decodable {
    let usedPercent: Double?
    let windowDurationMins: Int?
    let resetsAt: Double?
}

