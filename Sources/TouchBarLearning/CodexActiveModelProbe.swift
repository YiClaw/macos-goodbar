import Darwin
import Foundation
import OSLog

/// Executes up to three isolated Codex CLI requests in a fresh temporary
/// working session with the user's existing login, then verifies the recorded
/// session JSONL model fields, delegation/greeting markers and reply signature.
/// User hooks, MCP servers, rules and project files are not loaded. A configured
/// non-secret base URL is forwarded through an explicit temporary provider so
/// the probe follows the user's current Codex route.
struct CodexActiveModelProbe: Sendable {
    struct Limits: Sendable {
        var total: TimeInterval = 180
        var perRequest: TimeInterval = 60
        var preflight: TimeInterval = 10
    }

    private struct ProbeEndpoint: Sendable {
        let baseURL: String
        let source: CodexProbeEndpointSource
        let catalogPath: String?
        let usesLoopback: Bool
    }

    private struct SessionVerification: Sendable {
        let status: CodexModelSwitchStatus
        let reason: CodexProbeFailureReason
    }

    private static let logger = Logger(subsystem: "io.github.yihuirui.goodbar", category: "CodexActiveProbe")
    static let requiredPrimaryModel = "gpt-6.2-sol"
    private static let maxAuthBytes = 1_048_576
    private static let maxCatalogBytes = 4_194_304
    private static let probeBaseDirectoryName = "GoodBar-Codex-Probe"
    private static let staleProbeAge: TimeInterval = 15 * 60
    private let executableURL: URL?
    private let executableSource: CodexProbeExecutableSource
    private let resolutionFailure: CodexProbeLaunchFailure
    private let home: URL
    private let codexHome: URL
    private let limits: Limits
    private let environment: [String: String]
    private let temporaryBase: URL

    init(executableURL: URL? = nil, home: URL = URL(fileURLWithPath: NSHomeDirectory()), codexHome: URL? = nil,
         limits: Limits = .init(), environment: [String: String]? = nil, temporaryBase: URL? = nil) {
        let environment = environment ?? ProcessInfo.processInfo.environment
        self.home = home
        self.environment = environment
        self.limits = limits
        let executable = Self.resolveExecutable(explicit: executableURL, home: home)
        self.executableURL = executable.url
        self.executableSource = executable.source
        self.resolutionFailure = executable.failure
        self.codexHome = Self.resolveCodexHome(explicit: codexHome, home: home, environment: environment)
        self.temporaryBase = temporaryBase ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.probeBaseDirectoryName, isDirectory: true)
    }

    func run(onProgress: CodexProbeProgressHandler? = nil) async -> CodexModelSwitchResult {
        let operation = Task.detached(priority: .utility) { self.runSync(onProgress: onProgress) }
        return await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
    }

    private func runSync(onProgress: CodexProbeProgressHandler?) -> CodexModelSwitchResult {
        let startedAt = Date()
        var diagnostics = CodexProbeDiagnostics(stage: .resolveExecutable, requestCount: 0,
            executableSource: executableSource, endpointSource: .standardOpenAI,
            launchFailure: .none, launchErrorCode: nil, exitCode: nil, terminationSignal: nil,
            reason: .none, requestDurationsMs: [], totalDurationMs: 0)
        guard let executableURL, FileManager.default.isExecutableFile(atPath: executableURL.path), access(executableURL.path, X_OK) == 0 else {
            diagnostics.launchFailure = resolutionFailure == .none
                ? (FileManager.default.fileExists(atPath: executableURL?.path ?? "") ? .notExecutable : .executableNotFound)
                : resolutionFailure
            return finish(.executionFailed, summary: "找不到可执行的 Codex CLI。", diagnostics: diagnostics, startedAt: startedAt)
        }
        if Task.isCancelled {
            diagnostics.stage = .launch
            diagnostics.reason = .cancelled
            return finish(.cancelled, summary: CodexModelSwitchStatus.cancelled.message, diagnostics: diagnostics, startedAt: startedAt)
        }

        // Validate the configured route before starting any child process. A
        // rejected target must not receive a login preflight or real credentials.
        let configuration = loadConfiguration()
        guard let endpoint = probeEndpoint(configuration) else {
            diagnostics.stage = .resolveModels
            diagnostics.reason = .endpointRejected
            return finish(.executionFailed,
                          summary: "配置的 Codex 目标地址不受支持，未发送任何请求。",
                          diagnostics: diagnostics, startedAt: startedAt)
        }
        diagnostics.endpointSource = endpoint.source

        Self.cleanupStaleArtifacts(in: temporaryBase)
        let preflightOutcome: ProcessOutcome
        do {
            let fm = FileManager.default
            let preflightRoot = temporaryBase.appendingPathComponent("run-\(getpid())-\(UUID().uuidString)", isDirectory: true)
            let preflightHome = preflightRoot.appendingPathComponent("home", isDirectory: true)
            defer { Self.removeProbeArtifacts(at: preflightRoot, underBase: temporaryBase) }
            try fm.createDirectory(at: temporaryBase, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryBase.path)
            try fm.createDirectory(at: preflightRoot, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: preflightHome, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            let authSource = codexHome.appendingPathComponent("auth.json")
            if fm.fileExists(atPath: authSource.path) {
                try Self.copyCredentialReadOnly(from: authSource,
                                                to: preflightHome.appendingPathComponent("auth.json"))
            }
            onProgress?(.preflight)
            diagnostics.stage = .preflight
            preflightOutcome = runProcess(arguments: ["login", "status"], workingDirectory: preflightRoot,
                                          environment: childEnvironment(endpoint: nil, sessionHome: preflightHome),
                                          timeout: min(limits.preflight, limits.total))
        } catch {
            diagnostics.stage = .preflight
            diagnostics.launchFailure = .workspaceUnavailable
            diagnostics.reason = .preflightFailed
            return finish(.executionFailed, summary: "无法准备隔离的登录预检目录。", diagnostics: diagnostics, startedAt: startedAt)
        }
        switch preflightOutcome {
        case .launchFailed(let failure, let code):
            diagnostics.stage = .launch
            diagnostics.launchFailure = failure
            diagnostics.launchErrorCode = code
            diagnostics.reason = .preflightFailed
            return finish(.executionFailed, summary: "Codex CLI 登录预检无法启动。", diagnostics: diagnostics, startedAt: startedAt)
        case .timedOut(let signal):
            diagnostics.terminationSignal = signal
            diagnostics.reason = .timedOut
            return finish(.timedOut, summary: "Codex CLI 登录预检超时。", diagnostics: diagnostics, startedAt: startedAt)
        case .networkRetry(let signal):
            diagnostics.terminationSignal = signal
            diagnostics.reason = .preflightFailed
            return finish(.executionFailed, summary: "Codex CLI 登录预检失败。", diagnostics: diagnostics, startedAt: startedAt)
        case .cancelled(let signal):
            diagnostics.terminationSignal = signal
            diagnostics.reason = .cancelled
            return finish(.cancelled, summary: CodexModelSwitchStatus.cancelled.message, diagnostics: diagnostics, startedAt: startedAt)
        case .exited(let exitCode, let signal, let stdout, let stderr):
            if exitCode == 0, !Self.containsLoginFailure(stdout) {
                break
            }
            if Self.containsLoginFailure(stdout) || Self.containsLoginFailure(stderr) || Self.isLoginFailure(stderr) {
                diagnostics.exitCode = exitCode >= 0 ? exitCode : nil
                diagnostics.terminationSignal = signal
                diagnostics.reason = .loginRequired
                return finish(.notLoggedIn, summary: "Codex CLI 当前未登录。", diagnostics: diagnostics, startedAt: startedAt)
            }
            diagnostics.exitCode = exitCode >= 0 ? exitCode : nil
            diagnostics.terminationSignal = signal
            diagnostics.reason = .preflightFailed
            return finish(.executionFailed, summary: "Codex CLI 登录预检失败。", diagnostics: diagnostics, startedAt: startedAt)
        }

        onProgress?(.resolvingModels)
        diagnostics.stage = .resolveModels
        let catalog = officialCatalog(configuration.catalogPath)
        let selection = configuredModels(catalog: catalog)
        guard let primary = selection.primary, let alternate = selection.alternate else {
            diagnostics.reason = selection.failure
            if selection.failure == .primaryModelUnavailable {
                return finish(.modelUnavailable, summary: CodexModelSwitchStatus.modelUnavailable.message,
                              diagnostics: diagnostics, startedAt: startedAt)
            }
            return finish(.unknown, summary: "当前可用模型目录中没有与主模型不同的备用模型，未执行主动探测请求。",
                          diagnostics: diagnostics, startedAt: startedAt)
        }
        if Task.isCancelled {
            diagnostics.stage = .workspace
            diagnostics.reason = .cancelled
            return finish(.cancelled, summary: CodexModelSwitchStatus.cancelled.message, diagnostics: diagnostics, startedAt: startedAt)
        }

        onProgress?(.preparingWorkspace)
        diagnostics.stage = .workspace
        Self.cleanupStaleArtifacts(in: temporaryBase)
        let runRoot = temporaryBase.appendingPathComponent("run-\(getpid())-\(UUID().uuidString)", isDirectory: true)
        let workspace = runRoot.appendingPathComponent("workspace", isDirectory: true)
        let sessionHome = runRoot.appendingPathComponent("home", isDirectory: true)
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: temporaryBase, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryBase.path)
            try fm.createDirectory(at: runRoot, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: workspace, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: sessionHome, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            Self.removeProbeArtifacts(at: runRoot, underBase: temporaryBase)
            diagnostics.launchFailure = .workspaceUnavailable
            diagnostics.reason = .preflightFailed
            return finish(.executionFailed, summary: "无法准备隔离的临时目录。", diagnostics: diagnostics, startedAt: startedAt)
        }
        defer {
            Self.removeProbeArtifacts(at: runRoot, underBase: temporaryBase)
        }
        let authSource = codexHome.appendingPathComponent("auth.json")
        if FileManager.default.fileExists(atPath: authSource.path) {
            do {
                try Self.copyCredentialReadOnly(from: authSource,
                                                to: sessionHome.appendingPathComponent("auth.json"))
            } catch {
                diagnostics.reason = .preflightFailed
                return finish(.executionFailed, summary: "无法准备隔离的探测会话目录。", diagnostics: diagnostics, startedAt: startedAt)
            }
        }

        let models = [primary, alternate, primary]
        let parentID = UUID().uuidString.lowercased()
        let childEnvironment = childEnvironment(endpoint: endpoint, sessionHome: sessionHome)
        var sessionID: String?
        for (index, model) in models.enumerated() {
            if Task.isCancelled {
                diagnostics.stage = .execute
                diagnostics.reason = .cancelled
                return finish(.cancelled, summary: CodexModelSwitchStatus.cancelled.message, diagnostics: diagnostics, startedAt: startedAt)
            }
            let remaining = limits.total - Date().timeIntervalSince(startedAt)
            guard remaining > 0 else {
                diagnostics.stage = .execute
                diagnostics.reason = .timedOut
                return finish(.timedOut, summary: "主动探测超过总时限。", diagnostics: diagnostics, startedAt: startedAt)
            }
            diagnostics.stage = .execute
            onProgress?(.requesting(index: index + 1, total: models.count))
            let prompt = Self.greetingPrompt(index: index + 1, total: models.count, model: model, parentID: parentID)
            let arguments = Self.executionArguments(model: model, workspace: workspace, endpoint: endpoint,
                                                    prompt: prompt, sessionID: sessionID)
            let attemptStarted = Date()
            let outcome = runProcess(arguments: arguments, workingDirectory: workspace,
                                     environment: childEnvironment, timeout: min(limits.perRequest, remaining))
            let attemptDuration = max(0, Int(Date().timeIntervalSince(attemptStarted) * 1_000))
            if case .launchFailed = outcome {
                // posix_spawn failed before a child existed; no model request was made.
            } else {
                diagnostics.requestCount += 1
                diagnostics.requestDurationsMs.append(attemptDuration)
            }
            switch outcome {
            case .launchFailed(let failure, let code):
                diagnostics.stage = .launch
                diagnostics.launchFailure = failure
                diagnostics.launchErrorCode = code
                diagnostics.reason = .launchFailed
                return finish(.executionFailed, summary: "第 \(index + 1) 次主动探测无法启动 CLI。", diagnostics: diagnostics, startedAt: startedAt)
            case .timedOut(let signal):
                diagnostics.stage = .execute
                diagnostics.terminationSignal = signal
                diagnostics.reason = .timedOut
                return finish(.timedOut, summary: "第 \(index + 1) 次主动探测超时。", diagnostics: diagnostics, startedAt: startedAt)
            case .networkRetry(let signal):
                diagnostics.stage = .execute
                diagnostics.terminationSignal = signal
                diagnostics.reason = .networkError
                return finish(.networkFailed, summary: "第 \(index + 1) 次主动探测无法连接 Codex；已停止 CLI 的自动重连。", diagnostics: diagnostics, startedAt: startedAt)
            case .cancelled(let signal):
                diagnostics.stage = .execute
                diagnostics.terminationSignal = signal
                diagnostics.reason = .cancelled
                return finish(.cancelled, summary: CodexModelSwitchStatus.cancelled.message, diagnostics: diagnostics, startedAt: startedAt)
            case .exited(let exitCode, let signal, let stdout, let stderr):
                diagnostics.exitCode = exitCode >= 0 ? exitCode : nil
                diagnostics.terminationSignal = signal
                if exitCode == 0, Self.hasTurnCompleted(stdout) {
                    if index == 0 {
                        guard let identified = Self.threadID(from: stdout), UUID(uuidString: identified) != nil else {
                            diagnostics.stage = .validateResponse
                            diagnostics.reason = .sessionRecordIncomplete
                            return finish(.unknown, summary: "临时会话标识缺失，无法读取会话记录并判断模型切换。", diagnostics: diagnostics, startedAt: startedAt)
                        }
                        sessionID = identified
                    }
                    onProgress?(.requestCompleted(index: index + 1, total: models.count))
                    continue
                }
                if exitCode == 0 {
                    diagnostics.stage = .validateResponse
                    diagnostics.reason = .missingCompletion
                    return finish(.executionFailed, summary: "第 \(index + 1) 次主动探测未返回完成事件（退出码 0）。", diagnostics: diagnostics, startedAt: startedAt)
                }
                let failure = Self.classifyFailure(stdout: stdout, stderr: stderr, exitCode: exitCode)
                let status: CodexModelSwitchStatus
                switch failure {
                case .loginRequired: status = .notLoggedIn
                case .quotaLimited: status = .quotaInsufficient
                case .networkError: status = .networkFailed
                default: status = .executionFailed
                }
                diagnostics.reason = status == .executionFailed && model.caseInsensitiveCompare(primary) == .orderedSame
                    ? .primaryModelFailed : failure
                return finish(status, summary: "第 \(index + 1) 次主动探测未完成（退出码 \(exitCode)）。", diagnostics: diagnostics, startedAt: startedAt)
            }
        }
        guard let sessionID else {
            diagnostics.stage = .validateResponse
            diagnostics.reason = .sessionRecordIncomplete
            return finish(.unknown, summary: "临时会话标识缺失，无法读取会话记录并判断模型切换。", diagnostics: diagnostics, startedAt: startedAt)
        }
        diagnostics.stage = .validateResponse
        let verification = Self.verifySession(sessionHome: sessionHome, sessionID: sessionID,
                                              parentID: parentID, models: models)
        guard verification.status == .succeeded else {
            diagnostics.reason = verification.reason
            return finish(verification.status, summary: verification.status.message, diagnostics: diagnostics, startedAt: startedAt)
        }
        diagnostics.stage = .completed
        onProgress?(.completed)
        return finish(.succeeded, summary: "三轮临时会话记录的目标模型字段、委派与问候标记、回复署名均符合设定序列；这只核验本地记录，不代表后端实际路由。", diagnostics: diagnostics, startedAt: startedAt)
    }

    private enum ProcessOutcome {
        case exited(exitCode: Int32, signal: Int32?, stdout: Data, stderr: Data)
        case launchFailed(CodexProbeLaunchFailure, Int32?)
        case timedOut(terminationSignal: Int32?)
        case networkRetry(terminationSignal: Int32?)
        case cancelled(terminationSignal: Int32?)
    }

    private func runProcess(arguments: [String], workingDirectory: URL, environment: [String: String], timeout: TimeInterval) -> ProcessOutcome {
        guard let executableURL else { return .launchFailed(.executableNotFound, nil) }
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]
        guard stdoutPipe.withUnsafeMutableBufferPointer({ Darwin.pipe($0.baseAddress) }) == 0 else {
            return .launchFailed(.spawnFailed, Int32(errno))
        }
        guard stderrPipe.withUnsafeMutableBufferPointer({ Darwin.pipe($0.baseAddress) }) == 0 else {
            let code = Int32(errno)
            close(stdoutPipe[0]); close(stdoutPipe[1])
            return .launchFailed(.spawnFailed, code)
        }
        let stdoutRead = stdoutPipe[0], stdoutWrite = stdoutPipe[1]
        let stderrRead = stderrPipe[0], stderrWrite = stderrPipe[1]
        func closeAllPipes() {
            for fd in [stdoutRead, stdoutWrite, stderrRead, stderrWrite] where fd >= 0 { close(fd) }
        }
        _ = fcntl(stdoutRead, F_SETFD, FD_CLOEXEC)
        _ = fcntl(stderrRead, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        var actionError = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        if actionError == 0 { actionError = posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path) }
        if actionError == 0 { actionError = posix_spawn_file_actions_adddup2(&actions, stdoutWrite, STDOUT_FILENO) }
        if actionError == 0 { actionError = posix_spawn_file_actions_adddup2(&actions, stderrWrite, STDERR_FILENO) }
        for fd in [stdoutRead, stdoutWrite, stderrRead, stderrWrite] where fd > STDERR_FILENO && actionError == 0 {
            actionError = posix_spawn_file_actions_addclose(&actions, fd)
        }
        guard actionError == 0 else {
            closeAllPipes()
            let failure: CodexProbeLaunchFailure = actionError == ENOENT ? .workspaceUnavailable : .spawnFailed
            return .launchFailed(failure, Int32(actionError))
        }

        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&attributes, flags)
        posix_spawnattr_setpgroup(&attributes, 0)

        let argumentStrings = [executableURL.path] + arguments
        let environmentStrings = environment.keys.sorted().compactMap { key in
            environment[key].map { "\(key)=\($0)" }
        }
        var argumentPointers: [UnsafeMutablePointer<CChar>?] = argumentStrings.map { strdup($0) }
        argumentPointers.append(nil)
        var environmentPointers: [UnsafeMutablePointer<CChar>?] = environmentStrings.map { strdup($0) }
        environmentPointers.append(nil)
        defer {
            for pointer in argumentPointers where pointer != nil { free(pointer) }
            for pointer in environmentPointers where pointer != nil { free(pointer) }
        }

        var pid: pid_t = 0
        let spawnError: Int32 = executableURL.path.withCString { path in
            argumentPointers.withUnsafeMutableBufferPointer { argv in
                environmentPointers.withUnsafeMutableBufferPointer { envp in
                    posix_spawn(&pid, path, &actions, &attributes, argv.baseAddress, envp.baseAddress)
                }
            }
        }
        if spawnError != 0 {
            closeAllPipes()
            return .launchFailed(Self.classifySpawnError(spawnError), spawnError)
        }
        close(stdoutWrite)
        close(stderrWrite)

        let stdout = LockedData(), stderr = LockedData()
        let readers = DispatchGroup()
        let readQueue = DispatchQueue(label: "io.github.yihuirui.goodbar.codex-probe.readers",
                                      qos: .utility, attributes: .concurrent)
        for (fd, sink, detectNetworkRetry) in [(stdoutRead, stdout, true), (stderrRead, stderr, false)] {
            readers.enter()
            readQueue.async {
                Self.readStream(fd: fd, into: sink, detectNetworkRetry: detectNetworkRetry)
                close(fd)
                readers.leave()
            }
        }

        let deadline = Date().addingTimeInterval(max(0.001, timeout))
        var status: Int32 = 0
        var reaped = false
        var waitFailed = false
        while !reaped {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                reaped = true
                break
            }
            if waited < 0 {
                if errno == EINTR { continue }
                waitFailed = true
                break
            }
            if stdout.networkRetryDetected {
                let signal = Self.terminateProcessGroup(pid: pid, status: &status)
                _ = readers.wait(timeout: .now() + 2.0)
                return .networkRetry(terminationSignal: signal)
            }
            if Task.isCancelled || Date() >= deadline {
                let cancelled = Task.isCancelled
                let signal = Self.terminateProcessGroup(pid: pid, status: &status)
                _ = readers.wait(timeout: .now() + 2.0)
                return cancelled ? .cancelled(terminationSignal: signal) : .timedOut(terminationSignal: signal)
            }
            Thread.sleep(forTimeInterval: 0.03)
        }

        if readers.wait(timeout: .now() + 2.0) == .timedOut {
            _ = kill(-pid, SIGKILL)
            _ = readers.wait(timeout: .now() + 2.0)
        }
        if waitFailed {
            return .exited(exitCode: -1, signal: nil, stdout: stdout.value, stderr: stderr.value)
        }
        let lowBits = status & 0x7f
        if lowBits == 0 {
            return .exited(exitCode: (status >> 8) & 0xff, signal: nil,
                           stdout: stdout.value, stderr: stderr.value)
        }
        return .exited(exitCode: -1, signal: lowBits, stdout: stdout.value, stderr: stderr.value)
    }

    /// Reads a child pipe incrementally so the probe can stop a CLI that starts
    /// its own unbounded reconnect loop after a transport failure. Only the
    /// fixed reconnect markers are inspected; prompt text and responses never
    /// leave this buffer.
    private static func readStream(fd: Int32, into sink: LockedData, detectNetworkRetry: Bool) {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var tail = Data()
        var stored = 0
        let limit = 1_048_576
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let chunk = Data(buffer[0..<count])
                if stored < limit {
                    let allowed = min(chunk.count, limit - stored)
                    sink.append(chunk.subdata(in: 0..<allowed))
                    stored += allowed
                }
                if detectNetworkRetry {
                    tail.append(chunk)
                    if tail.count > 256 { tail = tail.suffix(256) }
                    let text = String(decoding: tail, as: UTF8.self).lowercased()
                    if text.contains("reconnecting... waiting for network")
                        || text.contains("stream connection failed; waiting to retry") {
                        sink.markNetworkRetry()
                    }
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    private static func terminateProcessGroup(pid: pid_t, status: inout Int32) -> Int32? {
        _ = kill(-pid, SIGTERM)
        let graceDeadline = Date().addingTimeInterval(1.0)
        var reaped = false
        while Date() < graceDeadline {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                reaped = true
                break
            }
            if waited < 0, errno != EINTR { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        // Clear descendants even when the group leader already honored SIGTERM.
        _ = kill(-pid, SIGKILL)
        if !reaped {
            while true {
                let waited = waitpid(pid, &status, 0)
                if waited == pid {
                    reaped = true
                    break
                }
                if waited < 0, errno != EINTR { break }
            }
        }
        guard reaped else { return nil }
        let lowBits = status & 0x7f
        return lowBits == 0 ? nil : lowBits
    }

    private struct ModelConfiguration {
        var model: String?
        var activeProfile: String?
        var profiles: [(name: String, model: String)] = []
        var catalogPath: String?
        var openAIBaseURL: String?
    }

    private func loadConfiguration() -> ModelConfiguration {
        let configURL = codexHome.appendingPathComponent("config.toml")
        let text = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        return Self.parseConfiguration(text)
    }

    private func configuredModels(catalog: [String]) -> (primary: String?, alternate: String?, failure: CodexProbeFailureReason) {
        guard let primary = catalog.first(where: {
            $0.caseInsensitiveCompare(Self.requiredPrimaryModel) == .orderedSame
        }) else {
            return (nil, nil, .primaryModelUnavailable)
        }
        guard let alternate = catalog.first(where: { $0.caseInsensitiveCompare(primary) != .orderedSame }) else {
            return (primary, nil, .modelsUnavailable)
        }
        return (primary, alternate, .none)
    }

    private func probeEndpoint(_ configuration: ModelConfiguration) -> ProbeEndpoint? {
        let standard = "https://api.openai.com/v1"
        let safeCatalogPath = resolvedCatalogArgument(configuration.catalogPath)
        guard let raw = configuration.openAIBaseURL else {
            return ProbeEndpoint(baseURL: standard, source: .standardOpenAI,
                                 catalogPath: safeCatalogPath, usesLoopback: false)
        }
        guard let url = Self.safeBaseURL(raw) else { return nil }
        return ProbeEndpoint(baseURL: url.absoluteString, source: .configured,
                             catalogPath: safeCatalogPath, usesLoopback: Self.isLoopback(url))
    }

    private func resolvedCatalogURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : codexHome.appendingPathComponent(expanded)
    }

    private func resolvedCatalogArgument(_ path: String?) -> String? {
        guard let url = resolvedCatalogURL(path) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        let standardized = url.standardizedFileURL.path
        guard !standardized.contains("\""), !standardized.contains("\\"),
              !standardized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return standardized
    }

    private static func safeBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048,
              !trimmed.contains("\""), !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = normalizedHost(components.host), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              let url = components.url else { return nil }
        let loopback = isLoopbackHost(host)
        switch scheme {
        case "http":
            // Plaintext credentials are only allowed to loopback endpoints.
            guard loopback else { return nil }
        case "https":
            // Non-loopback targets must be official OpenAI HTTPS hosts.
            guard loopback || isOfficialOpenAIHost(host) else { return nil }
        default:
            return nil
        }
        return url
    }

    private static func normalizedHost(_ raw: String?) -> String? {
        guard var host = raw?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    private static func isOfficialOpenAIHost(_ host: String) -> Bool {
        host == "chatgpt.com" || host.hasSuffix(".chatgpt.com")
            || host == "api.openai.com" || host.hasSuffix(".openai.com")
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return (UInt32(bigEndian: ipv4.s_addr) & 0xFF00_0000) == 0x7F00_0000
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return withUnsafeBytes(of: &ipv6) { raw in
                let bytes = Array(raw)
                return bytes.count == 16 && bytes.prefix(15).allSatisfy { $0 == 0 } && bytes.last == 1
            }
        }
        return false
    }

    private static func isLoopback(_ url: URL) -> Bool {
        guard let host = normalizedHost(url.host) else { return false }
        return isLoopbackHost(host)
    }

    private static func greetingPrompt(index: Int, total: Int, model: String, parentID: String) -> String {
        "<source_thread_id>\(parentID)</source_thread_id><input>【独立工作会话｜问候 \(index)/\(total)】</input> 本轮目标为 \(model)。请只回复两行：第一行 你好，第二行 使用模型：\(model)。不要调用工具，不要添加其他内容。"
    }

    private static func executionArguments(model: String, workspace: URL, endpoint: ProbeEndpoint,
                                           prompt: String, sessionID: String?) -> [String] {
        var arguments: [String]
        if let sessionID {
            arguments = ["--ask-for-approval", "never", "exec", "resume",
                         "--ignore-user-config", "--ignore-rules", "--json",
                         "--skip-git-repo-check", "--effort", "low",
                         "-c", "approval_policy=\"never\"",
                         "-c", "sandbox_mode=\"read-only\""]
            arguments += providerArguments(endpoint)
            arguments += ["--model", model, sessionID, prompt]
        } else {
            arguments = ["--ask-for-approval", "never", "exec",
                         "--ignore-user-config", "--ignore-rules", "--no-read-memories",
                         "--json", "--no-subagents",
                         "--sandbox", "read-only", "--skip-git-repo-check", "--effort", "low",
                         "-c", "approval_policy=\"never\"",
                         "-c", "sandbox_mode=\"read-only\""]
            arguments += providerArguments(endpoint)
            arguments += ["-C", workspace.path, "--model", model, prompt]
        }
        return arguments
    }

    private static func providerArguments(_ endpoint: ProbeEndpoint) -> [String] {
        var arguments = [
            "-c", "model_provider=\"goodbar_probe\"",
            "-c", "model_providers.goodbar_probe.name=\"goodbar_probe\"",
            "-c", "model_providers.goodbar_probe.base_url=\"\(endpoint.baseURL)\"",
            "-c", "model_providers.goodbar_probe.wire_api=\"responses\"",
            "-c", "model_providers.goodbar_probe.requires_openai_auth=true",
            "-c", "model_providers.goodbar_probe.request_max_retries=0",
            "-c", "model_providers.goodbar_probe.stream_max_retries=0",
            "-c", "model_providers.goodbar_probe.supports_websockets=false",
        ]
        if let catalogPath = endpoint.catalogPath {
            arguments += ["-c", "model_catalog_json=\"\(catalogPath)\""]
        }
        return arguments
    }

    /// Reads only model catalog metadata to choose an official, visible model
    /// that is supported by the installed CLI and has plan eligibility data.
    private func officialCatalog(_ path: String?) -> [String] {
        guard let url = resolvedCatalogURL(path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= Self.maxCatalogBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= Self.maxCatalogBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["models"] as? [[String: Any]] else { return [] }
        let ranked = items.enumerated().filter { _, item in
            guard let slug = item["slug"] as? String, CodexModelIdentifier.isValid(slug) else { return false }
            guard item["visibility"] as? String != "hide", item["supported_in_api"] as? Bool != false else { return false }
            return !((item["available_in_plans"] as? [String]) ?? []).isEmpty
        }.sorted { lhs, rhs in
            let left = lhs.element["priority"] as? Int ?? Int.max
            let right = rhs.element["priority"] as? Int ?? Int.max
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        return ranked.compactMap { $0.element["slug"] as? String }
    }

    private static func parseConfiguration(_ text: String) -> ModelConfiguration {
        var result = ModelConfiguration()
        var atTopLevel = true
        var profileSection = ""
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                atTopLevel = false
                let name = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                if name.hasPrefix("profiles."), name.split(separator: ".").count == 2 {
                    profileSection = name
                } else {
                    profileSection = ""
                }
                continue
            }
            guard let model = quotedValue(line, key: "model") else {
                if atTopLevel {
                    if let active = quotedValue(line, key: "profile") { result.activeProfile = active }
                    if let catalog = quotedValue(line, key: "model_catalog_json") { result.catalogPath = catalog }
                    if let baseURL = quotedValue(line, key: "openai_base_url") { result.openAIBaseURL = baseURL }
                }
                continue
            }
            if atTopLevel {
                result.model = model
            } else if !profileSection.isEmpty {
                let name = String(profileSection.dropFirst("profiles.".count))
                result.profiles.append((name, model))
            }
        }
        return result
    }

    private static func quotedValue(_ line: String, key: String) -> String? {
        let pieces = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces[0].trimmingCharacters(in: .whitespaces) == key else { return nil }
        let value = pieces[1].trimmingCharacters(in: .whitespaces)
        guard value.count >= 2, value.first == "\"", let end = value.dropFirst().firstIndex(of: "\"") else { return nil }
        return String(value[value.index(after: value.startIndex)..<end])
    }

    private static func resolveExecutable(explicit: URL?, home: URL) -> (url: URL?, source: CodexProbeExecutableSource, failure: CodexProbeLaunchFailure) {
        if let explicit {
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: explicit.path, isDirectory: &isDirectory) else { return (nil, .injected, .executableNotFound) }
            guard !isDirectory.boolValue, fm.isExecutableFile(atPath: explicit.path), access(explicit.path, X_OK) == 0 else { return (nil, .injected, .notExecutable) }
            return (explicit, .injected, .none)
        }
        let candidates: [(URL, CodexProbeExecutableSource)] = [
            (home.appendingPathComponent(".local/bin/codex"), .userLocal),
            (URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"), .bundled),
            (URL(fileURLWithPath: "/opt/homebrew/bin/codex"), .homebrew),
            (URL(fileURLWithPath: "/usr/local/bin/codex"), .usrLocal),
        ]
        let fm = FileManager.default
        var existingButNotExecutable = false
        for (url, source) in candidates {
            guard fm.fileExists(atPath: url.path) else { continue }
            if fm.isExecutableFile(atPath: url.path), access(url.path, X_OK) == 0 { return (url, source, .none) }
            existingButNotExecutable = true
        }
        return (nil, .none, existingButNotExecutable ? .notExecutable : .executableNotFound)
    }

    private static func resolveCodexHome(explicit: URL?, home: URL, environment: [String: String]) -> URL {
        if let explicit { return explicit }
        let defaultHome = home.appendingPathComponent(".codex")
        let configured = environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        let nestedRuntime = environment["CODEX_SESSION_ID"] != nil || environment["CODEX_THREAD_ID"] != nil
            || environment["CODEX_TOOL_CALL_ID"] != nil
        if nestedRuntime {
            // A nested agent runtime may inject a managed account home and
            // thread identifiers into child processes. A user's ordinary Codex
            // home is the stable default; use the managed home only when no
            // ordinary configuration or session tree exists.
            if usableCodexHome(defaultHome) || configured == nil { return defaultHome }
            return usableCodexHome(configured!) ? configured! : defaultHome
        }
        return configured ?? defaultHome
    }

    private static func usableCodexHome(_ home: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: home.appendingPathComponent("config.toml").path)
            || fm.fileExists(atPath: home.appendingPathComponent("sessions").path)
            || fm.fileExists(atPath: home.appendingPathComponent("archived_sessions").path)
    }

    /// Copies the user's login into the temporary private CODEX_HOME as a
    /// read-only regular file. The real auth.json is never linked, modified or
    /// exposed to the child process. The copy is removed when the probe ends.
    private static func copyCredentialReadOnly(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= maxAuthBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard !data.isEmpty, data.count <= maxAuthBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try data.write(to: destination, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
    }

    /// Removes leftovers from a previous crash or force-quit. Live sibling
    /// probes are preserved by their recorded PID; entries older than the
    /// maximum probe lifetime are removed even if the PID was reused. Legacy
    /// top-level probe directories without a PID are only removed when stale.
    static func cleanupStaleArtifacts(in base: URL? = nil, now: Date = Date()) {
        let fm = FileManager.default
        let root = base ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(probeBaseDirectoryName, isDirectory: true)
        if let entries = try? fm.contentsOfDirectory(at: root,
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: []) {
            for url in entries {
                guard let pid = probeRunOwnerPID(url.lastPathComponent) else { continue }
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let old = now.timeIntervalSince(modified) > staleProbeAge
                if old || !processIsAlive(pid) {
                    removeStaleEntry(url)
                }
            }
        }
        guard base == nil else { return }
        let temporary = FileManager.default.temporaryDirectory
        if let entries = try? fm.contentsOfDirectory(at: temporary,
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: []) {
            for url in entries where url.lastPathComponent.hasPrefix("GoodBar-Codex-Probe-") {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if now.timeIntervalSince(modified) > staleProbeAge {
                    removeStaleEntry(url)
                }
            }
        }
    }

    private static func probeRunOwnerPID(_ name: String) -> pid_t? {
        guard name.hasPrefix("run-") else { return nil }
        let rest = name.dropFirst(4)
        guard let dash = rest.firstIndex(of: "-") else { return nil }
        let pidText = rest[..<dash]
        let uuidText = rest[rest.index(after: dash)...]
        guard let pid = Int32(pidText), pid > 0, UUID(uuidString: String(uuidText)) != nil else { return nil }
        return pid
    }

    private static func processIsAlive(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private static func removeStaleEntry(_ url: URL) {
        let fm = FileManager.default
        if (try? fm.removeItem(at: url)) != nil { return }
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) {
            for case let child as URL in enumerator {
                let isLink = (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                if !isLink {
                    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
                }
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        try? fm.removeItem(at: url)
    }

    private static func removeProbeArtifacts(at url: URL, underBase base: URL) {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        guard parent.path == base.standardizedFileURL.path,
              probeRunOwnerPID(url.lastPathComponent) != nil else { return }
        removeStaleEntry(url)
    }

    private func childEnvironment(endpoint: ProbeEndpoint?, sessionHome: URL? = nil) -> [String: String] {
        var child: [String: String] = [:]
        let passThrough = ["USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR", "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS",
                           "REQUESTS_CA_BUNDLE", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
                           "http_proxy", "https_proxy", "all_proxy", "no_proxy"]
        for key in passThrough {
            if let value = environment[key], !value.isEmpty { child[key] = value }
        }
        child["HOME"] = home.path
        child["CODEX_HOME"] = (sessionHome ?? codexHome).path
        child["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        child["TERM"] = "dumb"
        child["NO_COLOR"] = "1"
        if endpoint?.usesLoopback == true {
            for key in ["NO_PROXY", "no_proxy"] {
                let existing = child[key] ?? ""
                child[key] = existing.isEmpty ? "127.0.0.1,localhost,::1" : existing + ",127.0.0.1,localhost,::1"
            }
        }
        return child
    }

    private static func threadID(from stdout: Data) -> String? {
        for line in stdout.split(separator: 10, omittingEmptySubsequences: true) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  event["type"] as? String == "thread.started",
                  let identifier = event["thread_id"] as? String, !identifier.isEmpty else { continue }
            return identifier
        }
        return nil
    }

    /// Reads only this probe's isolated temporary session JSONL. Verification
    /// follows the upstream codex-model-switch rules adapted to the CLI's
    /// recorded UserMessage item: each turn must carry the expected model in
    /// every `turn_context` and `token_usage_record`, the parent delegation and
    /// greeting N/3 markers in the recorded user message, a completion event,
    /// and the exact two-line greeting/signature reply. No transcript text is
    /// logged or returned; only fixed status and reason categories leave here.
    private static func verifySession(sessionHome: URL, sessionID: String, parentID: String,
                                      models: [String]) -> SessionVerification {
        let fm = FileManager.default
        var paths: [URL] = []
        for folder in ["sessions", "archived_sessions"] {
            let root = sessionHome.appendingPathComponent(folder)
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let path as URL in enumerator
            where path.pathExtension == "jsonl" && path.lastPathComponent.hasSuffix("-\(sessionID).jsonl") {
                if (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    paths.append(path)
                }
            }
        }
        guard paths.count <= 1 else {
            return SessionVerification(status: .parseFailed, reason: .sessionRecordParseFailed)
        }
        guard let path = paths.first else {
            return SessionVerification(status: .unknown, reason: .sessionRecordIncomplete)
        }
        let data: Data
        do {
            let values = try path.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? 0) <= 16_777_216 else {
                return SessionVerification(status: .readFailed, reason: .sessionRecordReadFailed)
            }
            data = try Data(contentsOf: path)
        } catch {
            return SessionVerification(status: .readFailed, reason: .sessionRecordReadFailed)
        }

        struct RecordedRound {
            let turnID: String
            var contextModels: [String] = []
            var usageModels: [String] = []
            var sawUserMessage = false
            var markerMatched = false
            var reply: String?
            var completed = false
        }

        var lines = data.split(separator: 10, omittingEmptySubsequences: true)
        if data.last != 10, !lines.isEmpty { lines.removeLast() }
        var rounds: [RecordedRound] = []
        var roundIndexByTurn: [String: Int] = [:]
        var sawSessionMeta = false
        let parentMarker = "<source_thread_id>\(parentID)</source_thread_id>"
        for rawLine in lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(rawLine)) as? [String: Any],
                  let type = event["type"] as? String,
                  let payload = event["payload"] as? [String: Any] else {
                return SessionVerification(status: .parseFailed, reason: .sessionRecordParseFailed)
            }
            if type == "session_meta" {
                guard payload["id"] as? String == sessionID else {
                    return SessionVerification(status: .parseFailed, reason: .sessionRecordParseFailed)
                }
                sawSessionMeta = true
                continue
            }
            if type == "event_msg" {
                let eventType = payload["type"] as? String
                if eventType == "task_started" {
                    guard let turnID = payload["turn_id"] as? String, !turnID.isEmpty,
                          roundIndexByTurn[turnID] == nil else {
                        return SessionVerification(status: .parseFailed, reason: .sessionRecordParseFailed)
                    }
                    roundIndexByTurn[turnID] = rounds.count
                    rounds.append(RecordedRound(turnID: turnID))
                    continue
                }
                guard let turnID = payload["turn_id"] as? String,
                      let index = roundIndexByTurn[turnID] else { continue }
                if eventType == "item_completed" {
                    guard let item = payload["item"] as? [String: Any],
                          item["type"] as? String == "UserMessage" else { continue }
                    rounds[index].sawUserMessage = true
                    let texts: [String]
                    if let content = item["content"] as? [[String: Any]] {
                        texts = content.compactMap { $0["text"] as? String }
                    } else if let text = item["content"] as? String {
                        texts = [text]
                    } else {
                        texts = []
                    }
                    let recordedPrompt = texts.joined(separator: "\n")
                    if recordedPrompt.contains(parentMarker)
                        && recordedPrompt.contains("【独立工作会话｜问候 \(index + 1)/\(models.count)】") {
                        rounds[index].markerMatched = true
                    }
                } else if eventType == "task_complete" {
                    rounds[index].reply = payload["last_agent_message"] as? String
                    rounds[index].completed = true
                }
            } else if type == "turn_context" || type == "token_usage_record" {
                guard let turnID = payload["turn_id"] as? String,
                      let index = roundIndexByTurn[turnID],
                      let model = payload["model"] as? String, !model.isEmpty else { continue }
                if type == "turn_context" {
                    rounds[index].contextModels.append(model)
                } else {
                    rounds[index].usageModels.append(model)
                }
            }
        }
        guard sawSessionMeta, !rounds.isEmpty else {
            return SessionVerification(status: .unknown, reason: .sessionRecordIncomplete)
        }
        guard rounds.count >= models.count else {
            return SessionVerification(status: .unknown, reason: .sessionRecordIncomplete)
        }
        guard rounds.count == models.count else {
            return SessionVerification(status: .anomaly, reason: .sessionRecordMismatch)
        }
        var incomplete = false
        for (index, round) in rounds.enumerated() {
            let target = models[index]
            if round.contextModels.contains(where: { $0.caseInsensitiveCompare(target) != .orderedSame })
                || round.usageModels.contains(where: { $0.caseInsensitiveCompare(target) != .orderedSame }) {
                return SessionVerification(status: .anomaly, reason: .sessionRecordMismatch)
            }
            if let reply = round.reply, !replyMatches(reply, model: target) {
                return SessionVerification(status: .anomaly, reason: .sessionRecordMismatch)
            }
            if round.contextModels.isEmpty || round.usageModels.isEmpty || !round.sawUserMessage
                || !round.completed || round.reply == nil {
                incomplete = true
                continue
            }
            if !round.markerMatched {
                return SessionVerification(status: .anomaly, reason: .sessionRecordMismatch)
            }
        }
        if incomplete {
            return SessionVerification(status: .unknown, reason: .sessionRecordIncomplete)
        }
        return SessionVerification(status: .succeeded, reason: .none)
    }

    private static func replyMatches(_ raw: String, model: String) -> Bool {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count == 2 else { return false }
        guard ["你好", "你好！", "你好!", "你好。"].contains(lines[0]) else { return false }
        let prefix = "使用模型："
        guard lines[1].hasPrefix(prefix) else { return false }
        let signature = lines[1].dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return !signature.isEmpty && signature.caseInsensitiveCompare(model) == .orderedSame
    }

    private static func classifySpawnError(_ code: Int32) -> CodexProbeLaunchFailure {
        switch code {
        case EACCES, EPERM: return .permissionDenied
        case ENOENT: return .spawnNotFound
        case ENOEXEC, EBADARCH, EBADMACHO: return .invalidExecutable
        default: return .spawnFailed
        }
    }

    private static func containsLoginFailure(_ data: Data) -> Bool {
        isLoginFailure(data)
    }

    private static func isLoginFailure(_ data: Data) -> Bool {
        let text = String(decoding: data.prefix(8_192), as: UTF8.self).lowercased()
        return text.contains("not logged in") || text.contains("login required") || text.contains("unauthorized")
            || text.contains("authentication required") || text.contains("please log in")
    }

    private static func hasTurnCompleted(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).split(separator: "\n").contains { line in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }
            return event["type"] as? String == "turn.completed"
        }
    }

    private static func classifyFailure(stdout: Data, stderr: Data, exitCode: Int32) -> CodexProbeFailureReason {
        let text = (String(decoding: stdout.prefix(16_384), as: UTF8.self) + " "
                    + String(decoding: stderr.prefix(16_384), as: UTF8.self)).lowercased()
        if isLoginFailure(Data(text.utf8)) || text.contains(" 401") || text.contains("unauthorized") { return .loginRequired }
        if text.contains("rate limit") || text.contains("quota") || text.contains("billing") || text.contains("usage limit")
            || text.contains("too many requests") || text.contains(" 429") { return .quotaLimited }
        if text.contains("connection refused") || text.contains("failed to connect") || text.contains("error sending request")
            || text.contains("network error") || text.contains("dns error") || text.contains("timed out")
            || text.contains("certificate") || text.contains("tls error") || text.contains(" 502")
            || text.contains(" 503") || text.contains(" 504") || text.contains(" 500") { return .networkError }
        return .nonZeroExit
    }

    private func finish(_ status: CodexModelSwitchStatus, summary: String,
                        diagnostics input: CodexProbeDiagnostics, startedAt: Date) -> CodexModelSwitchResult {
        var diagnostics = input
        diagnostics.totalDurationMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
        let exit = diagnostics.exitCode.map(String.init) ?? "none"
        let signal = diagnostics.terminationSignal.map(String.init) ?? "none"
        let launchCode = diagnostics.launchErrorCode.map(String.init) ?? "none"
        let durations = diagnostics.requestDurationsMs.map(String.init).joined(separator: ",")
        Self.logger.info("stage=\(diagnostics.stage.rawValue, privacy: .public) request_count=\(diagnostics.requestCount, privacy: .public) executable_source=\(diagnostics.executableSource.rawValue, privacy: .public) endpoint_source=\(diagnostics.endpointSource.rawValue, privacy: .public) launch_failure=\(diagnostics.launchFailure.rawValue, privacy: .public) launch_error_code=\(launchCode, privacy: .public) exit_code=\(exit, privacy: .public) termination_signal=\(signal, privacy: .public) reason=\(diagnostics.reason.rawValue, privacy: .public) request_durations_ms=\(durations, privacy: .public) total_duration_ms=\(diagnostics.totalDurationMs, privacy: .public) result=\(status.rawValue, privacy: .public)")
        return CodexModelSwitchResult(status: status, summary: summary, rounds: [], checkedFields: [], sourcePath: nil, diagnostics: diagnostics)
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private var networkRetry = false
    func append(_ value: Data) { lock.lock(); storage.append(value); lock.unlock() }
    func markNetworkRetry() { lock.lock(); networkRetry = true; lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return storage }
    var networkRetryDetected: Bool { lock.lock(); defer { lock.unlock() }; return networkRetry }
}
