import Foundation

struct AIToolQuotaWindow: Equatable, Sendable {
    let label: String
    let remainingPercent: Double
    let resetsAt: Date?
    /// Provider-reported duration, when the protocol gives one. Consumers
    /// should use this value rather than treating primary/secondary as a
    /// stable window identity.
    var windowDurationMinutes: Int? = nil
    /// Time this individual window was last confirmed. Older snapshots may
    /// leave it nil and use their reading-level timestamp instead.
    var observedAt: Date? = nil

    func isExpired(at date: Date) -> Bool { resetsAt.map { $0 <= date } == true }

    func observed(at date: Date) -> Self {
        Self(label: label, remainingPercent: remainingPercent, resetsAt: resetsAt,
             windowDurationMinutes: windowDurationMinutes, observedAt: date)
    }
}

struct CodexQuotaReading: Equatable, Sendable {
    let accountID: String?
    let windows: [AIToolQuotaWindow]
}

struct AIToolQuotaReading: Equatable, Sendable {
    let windows: [AIToolQuotaWindow]
    let collectedAt: Date?
    let isLocalRecord: Bool
    let accountID: String?

    init(windows: [AIToolQuotaWindow], collectedAt: Date?, isLocalRecord: Bool, accountID: String? = nil) {
        self.windows = windows
        self.collectedAt = collectedAt
        self.isLocalRecord = isLocalRecord
        self.accountID = accountID
    }
}

enum AIToolReadError: Error, Equatable, Sendable {
    case unavailable, timedOut, invalidResponse, needsAuthorization, unsupported, failed, networkUnavailable
    case rateLimited(Date?)

    var message: String {
        switch self {
        case .unavailable: return "找不到工具或本机数据"
        case .timedOut: return "查询超时"
        case .invalidResponse: return "无法识别返回的数据"
        case .needsAuthorization: return "请检查登录或授权"
        case .unsupported: return "当前版本或套餐不提供此数据"
        case .failed: return "查询失败"
        case .networkUnavailable: return "无法连接 Codex 额度服务，请检查网络后刷新"
        case .rateLimited(let date):
            if let date { return "服务限流，可在 " + date.formatted(.dateTime.month().day().hour().minute()) + " 后重试" }
            return "服务限流，稍后自动允许重试"
        }
    }

    var retryAt: Date? {
        if case .rateLimited(let date) = self { return date }
        return nil
    }
}
