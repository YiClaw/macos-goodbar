import Foundation

/// States shared by the active probe and the retained local-history parser.
/// `anomaly` means recorded fields disagree with the requested sequence; it
/// does not claim anything about upstream model routing.
enum CodexModelSwitchStatus: String, Equatable, Sendable {
    case idle, running, succeeded, anomaly, unknown
    case missingInput, notLoggedIn, unsupportedFormat, readFailed, parseFailed, networkFailed, timedOut, cancelled, upstreamChanged, executionFailed, quotaInsufficient, modelUnavailable

    var title: String {
        switch self {
        case .idle: return "等待检测"
        case .running: return "检测中"
        case .succeeded: return "本地核验通过"
        case .anomaly: return "本地记录不一致"
        case .unknown: return "无法判断"
        case .missingInput: return "缺少输入"
        case .notLoggedIn: return "未找到登录会话"
        case .unsupportedFormat: return "暂无可测会话"
        case .readFailed: return "会话读取失败"
        case .parseFailed: return "记录解析失败"
        case .networkFailed: return "网络失败"
        case .timedOut: return "检测超时"
        case .cancelled: return "已取消"
        case .upstreamChanged: return "上游记录规则变化"
        case .executionFailed: return "主动探测失败"
        case .quotaInsufficient: return "Codex 额度不足"
        case .modelUnavailable: return "主模型不可用"
        }
    }

    var message: String {
        switch self {
        case .idle: return "输入会话 ID 后开始本地核验。"
        case .running: return "正在使用现有 Codex 登录执行最小主动探测…"
        case .succeeded: return "本地请求字段、响应模式和规则命中均符合设定序列。"
        case .anomaly: return "本地记录与设定序列不一致；这不能证明服务端已经降智。"
        case .unknown: return "记录不足，无法判断本轮模型。"
        case .missingInput: return "请填写工作会话 ID、主会话 ID 和两种不同的模型名。"
        case .notLoggedIn: return "无法使用当前 Codex 登录；请先完成 Codex 登录。"
        case .unsupportedFormat: return "已读取本机 Codex 会话，但没有找到满足测智条件的记录；数据不足，暂无可测会话。"
        case .readFailed: return "本机会话文件不可读；已隐藏路径与会话标识。"
        case .parseFailed: return "记录格式不完整或已变化，无法安全解析。"
        case .networkFailed: return "无法使用现有登录连接 Codex；已隐藏网络原始信息。"
        case .timedOut: return "主动探测超过时限，已停止并隐藏原始输出。"
        case .cancelled: return "检测已取消，未提交部分结果。"
        case .upstreamChanged: return "缺少当前规则要求的字段；请更新检测规则后重试。"
        case .executionFailed: return "Codex CLI 未能完成主动请求；已隐藏原始输出。"
        case .quotaInsufficient: return "Codex CLI 报告额度或速率限制；已隐藏原始输出。"
        case .modelUnavailable: return "指定的主模型不在当前可用模型目录中，未执行主动探测请求。"
        }
    }

    var compactMessage: String {
        switch self {
        case .running: return "测智中…"
        case .succeeded: return "未发现异常"
        case .anomaly: return "发现模式变化"
        case .notLoggedIn: return "需要先登录 Codex"
        case .unknown, .missingInput: return "无法判断"
        case .unsupportedFormat: return "数据不足 / 暂无可测会话"
        case .readFailed: return "会话读取失败"
        case .parseFailed: return "记录格式错误"
        case .timedOut: return "检测超时"
        case .cancelled: return "已取消"
        case .upstreamChanged: return "规则字段变化"
        case .networkFailed: return "无法连接 Codex"
        case .executionFailed: return "主动探测失败"
        case .quotaInsufficient: return "Codex 额度不足"
        case .modelUnavailable: return "主模型不在可用目录"
        default: return "数据不足 / 暂无可测会话"
        }
    }
}

enum CodexProbeStage: String, Equatable, Sendable {
    case resolveExecutable = "resolve_executable"
    case resolveHome = "resolve_home"
    case resolveModels = "resolve_models"
    case preflight = "preflight"
    case workspace = "workspace"
    case launch = "launch"
    case execute = "execute"
    case validateResponse = "validate_response"
    case completed = "completed"
}

enum CodexProbeExecutableSource: String, Equatable, Sendable {
    case none, bundled, userLocal, homebrew, usrLocal, injected
}

enum CodexProbeEndpointSource: String, Equatable, Sendable {
    case standardOpenAI = "standard_openai"
    case configured
}

enum CodexProbeLaunchFailure: String, Equatable, Sendable {
    case none
    case executableNotFound = "executable_not_found"
    case notExecutable = "not_executable"
    case permissionDenied = "permission_denied"
    case spawnNotFound = "spawn_not_found"
    case invalidExecutable = "invalid_executable"
    case spawnFailed = "spawn_failed"
    case workspaceUnavailable = "workspace_unavailable"
}

enum CodexProbeFailureReason: String, Equatable, Sendable {
    case none
    case endpointRejected = "endpoint_rejected"
    case modelsUnavailable = "models_unavailable"
    case primaryModelUnavailable = "primary_model_unavailable"
    case primaryModelFailed = "primary_model_failed"
    case sessionRecordIncomplete = "session_record_incomplete"
    case sessionRecordMismatch = "session_record_mismatch"
    case sessionRecordParseFailed = "session_record_parse_failed"
    case sessionRecordReadFailed = "session_record_read_failed"
    case loginRequired = "login_required"
    case preflightFailed = "preflight_failed"
    case launchFailed = "launch_failed"
    case nonZeroExit = "nonzero_exit"
    case missingCompletion = "missing_completion"
    case quotaLimited = "quota_limited"
    case networkError = "network_error"
    case timedOut = "timed_out"
    case cancelled
}

/// Fixed, non-sensitive progress messages emitted while a probe is running.
enum CodexProbeProgress: Equatable, Sendable {
    case preflight
    case resolvingModels
    case preparingWorkspace
    case requesting(index: Int, total: Int)
    case requestCompleted(index: Int, total: Int)
    case completed

    var message: String {
        switch self {
        case .preflight:
            return "正在检查 Codex 登录…"
        case .resolvingModels:
            return "正在读取当前模型配置…"
        case .preparingWorkspace:
            return "正在准备隔离目录…"
        case let .requesting(index, total):
            return "正在执行第 \(index)/\(total) 次短请求…"
        case let .requestCompleted(index, total):
            return "第 \(index)/\(total) 次已完成，正在继续…"
        case .completed:
            return "未发现异常"
        }
    }
}

typealias CodexProbeProgressHandler = @Sendable (CodexProbeProgress) -> Void

/// Fixed, redacted fields only. Paths, model identifiers, prompts, stdout and
/// stderr are deliberately absent from this type and its log line.
struct CodexProbeDiagnostics: Equatable, Sendable {
    var stage: CodexProbeStage
    var requestCount: Int
    var executableSource: CodexProbeExecutableSource
    var endpointSource: CodexProbeEndpointSource
    var launchFailure: CodexProbeLaunchFailure
    var launchErrorCode: Int32?
    var exitCode: Int32?
    var terminationSignal: Int32?
    var reason: CodexProbeFailureReason
    var requestDurationsMs: [Int]
    var totalDurationMs: Int
}

/// Model identifiers are passed as CLI arguments, compared in session records
/// and read from catalog metadata. Reject empty values, oversized values and
/// control/whitespace characters instead of trusting catalog or user input.
enum CodexModelIdentifier {
    static let maxUTF8Bytes = 128

    static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxUTF8Bytes, !value.contains("/") else { return false }
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "\"" || scalar == "\\" {
                return false
            }
        }
        return true
    }
}

struct CodexModelSwitchInput: Equatable, Sendable {
    var codexHome: URL
    var workerID: String
    var parentID: String
    var primaryModel: String
    var alternateModel: String

    init(codexHome: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex"),
         workerID: String, parentID: String, primaryModel: String, alternateModel: String) {
        self.codexHome = codexHome
        self.workerID = workerID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.parentID = parentID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.primaryModel = primaryModel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alternateModel = alternateModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CodexModelSwitchRound: Equatable, Sendable {
    let turnID: String
    let expectedModel: String
    let contextModel: String?
    let usageModel: String?
    let hasDelegationMarker: Bool
    let signatureModel: String?
    let complete: Bool

    var observedModel: String? { contextModel ?? usageModel ?? signatureModel }
}

struct CodexModelSwitchResult: Equatable, Sendable {
    let status: CodexModelSwitchStatus
    let summary: String
    let rounds: [CodexModelSwitchRound]
    let checkedFields: [String]
    let sourcePath: String?
    let diagnostics: CodexProbeDiagnostics?

    init(status: CodexModelSwitchStatus, summary: String, rounds: [CodexModelSwitchRound],
         checkedFields: [String], sourcePath: String?, diagnostics: CodexProbeDiagnostics? = nil) {
        self.status = status
        self.summary = summary
        self.rounds = rounds
        self.checkedFields = checkedFields
        self.sourcePath = sourcePath
        self.diagnostics = diagnostics
    }

    static func empty() -> Self {
        Self(status: .idle, summary: CodexModelSwitchStatus.idle.message,
             rounds: [], checkedFields: [], sourcePath: nil)
    }

    /// Short UI copy. Diagnostics contain only fixed categories, codes and
    /// counts; model identifiers, prompt text and raw CLI output are absent.
    var displayMessage: String {
        guard let diagnostics, status == .executionFailed else { return status.compactMessage }
        if diagnostics.reason == .endpointRejected {
            return "目标地址不受支持（仅允许本机或 OpenAI 官方 HTTPS）"
        }
        if diagnostics.launchFailure != .none {
            switch diagnostics.launchFailure {
            case .executableNotFound: return "无法启动 Codex（未找到可执行文件）"
            case .notExecutable: return "无法启动 Codex（没有执行权限）"
            case .permissionDenied: return "无法启动 Codex（权限被拒绝）"
            case .spawnNotFound: return "无法启动 Codex（启动目标不存在）"
            case .invalidExecutable: return "无法启动 Codex（可执行文件无效）"
            case .workspaceUnavailable: return "无法启动 Codex（临时目录不可用）"
            case .spawnFailed: return "无法启动 Codex（系统启动失败）"
            case .none: break
            }
        }
        if diagnostics.reason == .primaryModelFailed {
            if let exitCode = diagnostics.exitCode {
                return "主模型不可用（退出码 \(exitCode)）"
            }
            if let signal = diagnostics.terminationSignal {
                return "主模型不可用（信号 \(signal)）"
            }
            return "主模型不可用"
        }
        if let exitCode = diagnostics.exitCode {
            return "主动探测失败（退出码 \(exitCode)）"
        }
        if let signal = diagnostics.terminationSignal {
            return "主动探测被终止（信号 \(signal)）"
        }
        return status.compactMessage
    }
}

struct CodexModelSwitchRunGate: Equatable, Sendable {
    private(set) var isRunning = false
    mutating func begin() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        return true
    }
    mutating func finish() { isRunning = false }
}
