import Foundation
import CFNetwork

@main
struct CodexToolsClientCheck {
    static func main() async throws {
        try await checkCodexRateBuckets()
        try await checkCodexErrorClassification()
        try await checkProtocolHandshakeAndCleanup()
        try await checkSystemProxyRouting()
        try await checkTimeoutAndOutputBound()
        try checkExecutableDiscovery()
        print("CodexToolsClient checks passed")
    }

    private static func checkCodexRateBuckets() async throws {
        let recorder = RequestRecorder()
        let fixture = #"{"id":1,"result":{"accountId":"fixture-codex-account","rateLimits":{"limitId":"base_model_inference","primary":{"usedPercent":1,"windowDurationMins":60,"resetsAt":1730947200}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":300,"resetsAt":1730947200},"secondary":{"usedPercent":80,"windowDurationMins":10080,"resetsAt":1731552000}},"codex_other":{"limitId":"codex_other","primary":{"usedPercent":3,"windowDurationMins":60,"resetsAt":1730947200}}}}}"#
        let client = CodexToolsClient { request in
            recorder.append(request)
            return Data(fixture.utf8)
        }
        let reading = try await client.readRateLimits()
        let windows = reading.windows
        check(recorder.requests == [.rateLimitsRead], "rate limit uses the official read request")
        check(reading.accountID == "fixture-codex-account", "official accountId stays attached to the service reading")
        check(windows.count == 2, "only codex primary and secondary windows are returned")
        check(windows[0].label == "5小时" && windows[0].remainingPercent == 60,
              "primary uses 100 minus usedPercent and keeps its period")
        check(windows[0].resetsAt == Date(timeIntervalSince1970: 1_730_947_200),
              "primary reset timestamp is preserved")
        check(windows[1].label == "7天" && windows[1].remainingPercent == 20,
              "secondary uses 100 minus usedPercent and keeps its period")
        check(windows[0].windowDurationMinutes == 300 && windows[1].windowDurationMinutes == 10_080,
              "window identity uses each official duration, not primary/secondary position")
        check(windows[1].resetsAt == Date(timeIntervalSince1970: 1_731_552_000),
              "secondary reset timestamp is preserved")

        let partial = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":null,"windowDurationMins":300,"resetsAt":1730947200},"secondary":{"usedPercent":25,"windowDurationMins":30,"resetsAt":null}}}}}"#.utf8)
        }
        let partialWindows = try await partial.readRateLimits().windows
        check(partialWindows.count == 1 && partialWindows[0].label == "30分钟"
              && partialWindows[0].remainingPercent == 75 && partialWindows[0].resetsAt == nil,
              "missing fields are omitted instead of inferred")

        let noCodex = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimits":{"limitId":"base_model_inference","primary":{"usedPercent":11,"windowDurationMins":300,"resetsAt":1730947200}},"rateLimitsByLimitId":{"codex_other":{"limitId":"codex_other","primary":{"usedPercent":11,"windowDurationMins":300,"resetsAt":1730947200}}}}}"#.utf8)
        }
        let noCodexWindows = try await noCodex.readRateLimits().windows
        check(noCodexWindows.isEmpty, "other buckets are never substituted for codex")

        let invalidPercent = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":101,"windowDurationMins":300,"resetsAt":1730947200}}}}}"#.utf8)
        }
        do {
            _ = try await invalidPercent.readRateLimits()
            throw CheckFailure(message: "out-of-range quota should be rejected")
        } catch let error as AIToolReadError {
            check(error == .invalidResponse, "out-of-range usedPercent is rejected")
        }

        let reversed = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":1731552000},"secondary":{"usedPercent":40,"windowDurationMins":300,"resetsAt":1730947200}}}}}"#.utf8)
        }
        let reversedWindows = try await reversed.readRateLimits().windows
        check(reversedWindows.map(\.windowDurationMinutes) == [10_080, 300],
              "response ordering is preserved as data while duration remains authoritative")

        let unknownDuration = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":null,"resetsAt":null}}}}}"#.utf8)
        }
        let unknownWindows = try await unknownDuration.readRateLimits().windows
        check(unknownWindows.count == 1 && unknownWindows[0].windowDurationMinutes == nil
              && unknownWindows[0].label == "周期时长未知" && unknownWindows[0].remainingPercent == 0,
              "missing duration remains unidentified and a real zero is preserved")

        let duplicateDuration = CodexToolsClient { _ in
            Data(#"{"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":1,"windowDurationMins":300,"resetsAt":1730947200},"secondary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":1730947200}}}}}"#.utf8)
        }
        do {
            _ = try await duplicateDuration.readRateLimits()
            throw CheckFailure(message: "duplicate authoritative durations should fail")
        } catch let error as AIToolReadError {
            check(error == .invalidResponse, "duplicate authoritative windows are rejected as ambiguous")
        }
    }

    private static func checkCodexErrorClassification() async throws {
        let authRequired = CodexToolsClient { _ in
            Data(#"{"id":1,"error":{"code":-32603,"message":"codex account authentication required to read rate limits"}}"#.utf8)
        }
        do {
            _ = try await authRequired.readRateLimits()
            throw CheckFailure(message: "authentication-required error should fail")
        } catch let error as AIToolReadError {
            check(error == .needsAuthorization, "authentication-required quota error is not mislabeled rate limiting")
        }

        let networkFailure = CodexToolsClient { _ in
            Data(#"{"id":1,"error":{"code":-32603,"message":"error sending request: failed to fetch rate limits"}}"#.utf8)
        }
        do {
            _ = try await networkFailure.readRateLimits()
            throw CheckFailure(message: "network error should fail")
        } catch let error as AIToolReadError {
            check(error == .networkUnavailable, "network send/fetch errors have an actionable category, not a false cooldown")
        }
        check(AIToolReadError.networkUnavailable.message == "无法连接 Codex 额度服务，请检查网络后刷新",
              "the connection error gives the user a short network-and-refresh action")

        let rateLimited = CodexToolsClient { _ in
            Data(#"{"id":1,"error":{"code":429,"message":"too many requests"}}"#.utf8)
        }
        do {
            _ = try await rateLimited.readRateLimits()
            throw CheckFailure(message: "429 error should fail")
        } catch let error as AIToolReadError {
            check(error == .rateLimited(nil), "actual 429 remains rate-limited")
        }
    }

    private static func checkSystemProxyRouting() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let codeHome = root.appendingPathComponent("custom-codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codeHome, withIntermediateDirectories: true)
        let proxyEnabled = CodexSystemProxyConfiguration.isConfigured(settings: [
            kCFNetworkProxiesHTTPSEnable as String: NSNumber(value: true)
        ])
        let proxyDisabled = CodexSystemProxyConfiguration.isConfigured(settings: [
            kCFNetworkProxiesHTTPSEnable as String: NSNumber(value: false)
        ])
        check(proxyEnabled && !proxyDisabled, "system proxy routing follows the public enabled state")
        check(CodexAppServerTransport.shouldEnableSystemProxy(systemProxyConfigured: true, featureSupported: true)
              && !CodexAppServerTransport.shouldEnableSystemProxy(systemProxyConfigured: true, featureSupported: false)
              && !CodexAppServerTransport.shouldEnableSystemProxy(systemProxyConfigured: false, featureSupported: true),
              "the official feature override requires both a configured proxy and CLI support")

        let supportedArgsLog = root.appendingPathComponent("supported-args.txt")
        let supportedCLI = try writeExecutable(
            featureAwareFixture(supportsSystemProxy: true, argsLog: supportedArgsLog),
            named: "codex-supported", in: root
        )
        let probe = CodexSystemProxyFeatureProbe()
        async let firstProbe = probe.supportsSystemProxy(executableURL: supportedCLI)
        async let secondProbe = probe.supportsSystemProxy(executableURL: supportedCLI)
        let supported = await firstProbe
        let alsoSupported = await secondProbe
        check(supported && alsoSupported, "supported feature listing is reused for concurrent startup and refresh probes")
        let probeCount = try String(contentsOf: supportedArgsLog, encoding: .utf8)
        check(probeCount.split(separator: "\n").count == 1,
              "feature-list capability detection runs once for the selected CLI")
        let enabledArgs = CodexAppServerTransport.appServerArguments(executableURL: supportedCLI,
                                                                     enableSystemProxy: supported)
        check(enabledArgs.dropFirst().prefix(2).elementsEqual(["--enable", "respect_system_proxy"]),
              "a supported CLI gets only the documented per-process system proxy override")
        let enabledResponse = try CodexAppServerTransport.run(
            executableURL: supportedCLI, request: .rateLimitsRead,
            homeDirectory: home,
            environment: ["HOME": home.path, "CODEX_HOME": codeHome.path],
            enableSystemProxy: supported
        )
        check(String(decoding: enabledResponse, as: UTF8.self).contains("account/rateLimits/read") == false
              && String(decoding: enabledResponse, as: UTF8.self).contains("usedPercent"),
              "the supported CLI still completes the quota-only app-server exchange")
        let recordedArgs = try String(contentsOf: supportedArgsLog, encoding: .utf8)
        check(recordedArgs.contains("--enable respect_system_proxy app-server --listen stdio://"),
              "the temporary override is applied only to the app-server subprocess")

        let unsupportedArgsLog = root.appendingPathComponent("unsupported-args.txt")
        let unsupportedCLI = try writeExecutable(
            featureAwareFixture(supportsSystemProxy: false, argsLog: unsupportedArgsLog),
            named: "codex-older", in: root
        )
        let oldCLISupport = await CodexSystemProxyFeatureProbe().supportsSystemProxy(executableURL: unsupportedCLI)
        check(!oldCLISupport, "an older CLI with no listed feature is treated as unsupported")
        _ = try CodexAppServerTransport.run(
            executableURL: unsupportedCLI, request: .rateLimitsRead,
            homeDirectory: home,
            environment: ["HOME": home.path, "CODEX_HOME": codeHome.path],
            enableSystemProxy: oldCLISupport
        )
        let oldArgs = try String(contentsOf: unsupportedArgsLog, encoding: .utf8)
        check(oldArgs.contains("app-server --listen stdio://") && !oldArgs.contains("--enable"),
              "an older CLI never receives an unknown global feature flag")

        let retryCount = root.appendingPathComponent("probe-retry-count")
        let retryingCLI = try writeExecutable("""
        #!/bin/sh
        if [ "$1" = "features" ] && [ "$2" = "list" ]; then
            count=0
            [ -f '\(retryCount.path)' ] && count=$(cat '\(retryCount.path)')
            count=$((count + 1))
            printf '%s\\n' "$count" > '\(retryCount.path)'
            if [ "$count" = "1" ]; then exit 1; fi
            printf '%s\\n' 'respect_system_proxy (experimental) false'
            exit 0
        fi
        exit 0
        """, named: "codex-retry-probe", in: root)
        let retryProbe = CodexSystemProxyFeatureProbe()
        let firstAttempt = await retryProbe.supportsSystemProxy(executableURL: retryingCLI)
        check(!firstAttempt,
              "a temporary feature-list failure safely declines proxy override for that call")
        let secondAttempt = await retryProbe.supportsSystemProxy(executableURL: retryingCLI)
        check(secondAttempt,
              "a temporary feature-list failure is not cached as unsupported")
        let retryCountText = try String(contentsOf: retryCount, encoding: .utf8)
        check(retryCountText.trimmingCharacters(in: .whitespacesAndNewlines) == "2",
              "capability detection retries after a process-local probe failure")
    }

    private static func checkProtocolHandshakeAndCleanup() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let codeHome = root.appendingPathComponent("custom-codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: codeHome, withIntermediateDirectories: true)
        let executable = try writeExecutable(fixtureServer, named: "fake-codex", in: root)
        let raw = try CodexAppServerTransport.run(executableURL: executable,
                                                  request: .rateLimitsRead,
                                                  timeout: 3,
                                                  homeDirectory: home,
                                                  environment: ["HOME": home.path, "CODEX_HOME": codeHome.path])
        let client = CodexToolsClient { _ in raw }
        let reading = try await client.readRateLimits()
        check(reading == CodexQuotaReading(accountID: nil, windows: [AIToolQuotaWindow(
            label: "5小时", remainingPercent: 73,
            resetsAt: Date(timeIntervalSince1970: 1_730_947_200), windowDurationMinutes: 300)]),
              "fake app-server completes initialize, initialized, and quota-only exchange")
    }

    private static func checkTimeoutAndOutputBound() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let slow = try writeExecutable("#!/bin/sh\nsleep 5\n", named: "slow-codex", in: root)
        do {
            _ = try CodexAppServerTransport.run(executableURL: slow, request: .rateLimitsRead,
                                                timeout: 0.15, homeDirectory: home,
                                                environment: ["HOME": home.path])
            throw CheckFailure(message: "slow fake server should time out")
        } catch let error as AIToolReadError {
            check(error == .timedOut, "app-server initialization is time bounded")
        }

        let noisy = try writeExecutable(noisyFixtureServer, named: "noisy-codex", in: root)
        do {
            _ = try CodexAppServerTransport.run(executableURL: noisy, request: .rateLimitsRead,
                                                timeout: 2, maximumOutputBytes: 128, homeDirectory: home,
                                                environment: ["HOME": home.path])
            throw CheckFailure(message: "oversized fake response should fail")
        } catch let error as AIToolReadError {
            check(error == .invalidResponse, "app-server output is capped")
        }
    }

    private static func checkExecutableDiscovery() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let work = root.appendingPathComponent("work", isDirectory: true)
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let executable = try writeExecutable("#!/bin/sh\nexit 0\n", named: "codex", in: bin)
        let discovered = CodexCLIResolver.resolve(environment: ["HOME": home.path, "PATH": "."],
                                                   currentDirectory: work)
        check(discovered?.standardizedFileURL == executable.standardizedFileURL,
              "absolute normal fallback is found while relative PATH entries are ignored (expected \(executable.path), got \(discovered?.path ?? "none"))")

        let localExecutable = try writeExecutable("#!/bin/sh\nexit 0\n", named: "codex", in: work)
        let localPathResult = CodexCLIResolver.resolve(environment: ["HOME": home.path, "PATH": work.path],
                                                       currentDirectory: work)
        check(localPathResult?.standardizedFileURL != localExecutable.standardizedFileURL,
              "executables inside the working directory are not launched")
    }

    private static var fixtureServer: String {
        #"""
#!/bin/sh
IFS= read -r initialize || exit 31
case "$initialize" in *'"method":"initialize"'*) ;; *) exit 32 ;; esac
printf '%s\n' '{"id":0,"result":{}}'
IFS= read -r initialized || exit 33
case "$initialized" in *'"method":"initialized"'*) ;; *) exit 34 ;; esac
case "$initialized" in *'"params"'*) exit 38 ;; esac
IFS= read -r request || exit 35
case "$request" in
  *'"method":"account/rateLimits/read"'*) ;;
  *) exit 36 ;;
esac
case "$CODEX_HOME" in */custom-codex-home) ;; *) exit 37 ;; esac
printf '%s\n' '{"id":1,"result":{"accountId":null,"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":27,"windowDurationMins":300,"resetsAt":1730947200}}}}}'
exec /bin/sleep 30
"""#
    }

    private static func featureAwareFixture(supportsSystemProxy: Bool, argsLog: URL) -> String {
        let listedFeatures = supportsSystemProxy
            ? "respect_system_proxy (experimental) false"
            : "system_proxy_fallback (stable) true"
        let serverBody = fixtureServer.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        return """
        #!/bin/sh
        if [ "$1" = "features" ] && [ "$2" = "list" ]; then
            printf '%s\\n' 'feature-list-probe' >> '\(argsLog.path)'
            printf '%s\\n' '\(listedFeatures)'
            exit 0
        fi
        printf '%s\\n' "$*" >> '\(argsLog.path)'
        if [ "$1" = "--enable" ]; then
            [ "$2" = "respect_system_proxy" ] || exit 92
            shift 2
        fi
        [ "$1" = "app-server" ] || exit 93
        \(serverBody)
        """
    }

    private static var noisyFixtureServer: String {
        #"""
#!/bin/sh
IFS= read -r initialize || exit 41
printf '%s\n' '{"id":0,"result":{}}'
IFS= read -r initialized || exit 42
IFS= read -r request || exit 43
printf '%s' '{"id":1,"result":{"data":"'
i=0
while [ "$i" -lt 500 ]; do printf x; i=$((i + 1)); done
printf '%s\n' '"}}'
exec /bin/sleep 30
"""#
    }

    private static func temporaryDirectory() throws -> URL {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]
                       ?? FileManager.default.temporaryDirectory.path, isDirectory: true)
        let directory = base.appendingPathComponent("codex-tools-client-check-\(UUID().uuidString)",
                                                     isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func writeExecutable(_ contents: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try Data(contents.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError("FAIL: \(message)") }
    }
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [CodexToolsRequest] = []

    var requests: [CodexToolsRequest] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func append(_ request: CodexToolsRequest) {
        lock.lock()
        values.append(request)
        lock.unlock()
    }
}

private struct CheckFailure: Error {
    let message: String
}
