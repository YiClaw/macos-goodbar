import AppKit

private enum StatusDetailsLayout {
    static let panelWidth: CGFloat = 416
    static let horizontalMargin: CGFloat = 16
    static let bodyWidth: CGFloat = panelWidth - horizontalMargin * 2
    static let topInset: CGFloat = 14
    static let documentBottomInset: CGFloat = 8
    static let scrollToFooterGap: CGFloat = 8
    static let footerHeight: CGFloat = 30
    static let footerBottomInset: CGFloat = 12
    static let cardInnerWidth: CGFloat = bodyWidth - cardHorizontalPadding * 2
    static let quotaCardInnerWidth: CGFloat = (bodyWidth - cardSpacing) / 2 - cardHorizontalPadding * 2
    static let controlSpacing: CGFloat = 8
    static let cardSpacing: CGFloat = 6
    static let headingSpacing: CGFloat = 6
    static let sectionSpacing: CGFloat = 12
    static let cardHorizontalPadding: CGFloat = 12
    static let cardVerticalPadding: CGFloat = 9
    static let cardCornerRadius: CGFloat = 10
    static let iconButtonWidth: CGFloat = 44
}

struct StatusDetailsQuotaWindow: Equatable {
    let title: String
    let remainingPercent: Int?
    let resetText: String
    var sourceLabel: String? = nil
    var isStale: Bool? = nil
    var sourceUpdatedText: String? = nil
    var awaitingReset = false
}

struct StatusDetailsQuotaDetail: Equatable {
    let title: String
    let value: String
    var status: String? = nil
}

struct StatusDetailsMetric: Equatable {
    let symbol: String
    let title: String
    let value: String
    let accessibilityLabel: String
}

struct StatusDetailsSpeedRow: Equatable {
    let name: String
    let value: String
    let detail: String
}

// Temporary contract until QuotaForecastModel.swift is available for this target.
struct QuotaForecastSummary {
    let fiveHourRatePerHour: Double
    let sevenDayRatePerHour: Double
    let projectedRemainingAtReset: Double
    let recommendedRatePerHour: Double
    let hasEnoughData: Bool
}

struct StatusDetailsQuotaForecastRow: Equatable {
    let title: String
    let value: String
}

/// 按需测速的状态：未测、测速中，或带时间戳的上一次结果。
struct StatusDetailsSpeed: Equatable {
    var isMeasuring = false
    var rows: [StatusDetailsSpeedRow] = []
    var measuredAtText: String? = nil

    static let unmeasured = StatusDetailsSpeed()

    var hasResult: Bool { measuredAtText != nil }
}

struct StatusDetailsSnapshot: Equatable {
    let modeLabel: String
    let quotaWindows: [StatusDetailsQuotaWindow]
    let quotaIsStale: Bool
    let quotaAwaitingReset: Bool
    let quotaUpdatedText: String
    let tokenShortText: String
    let tokenExactText: String
    let tokenUpdatedText: String
    let tokenIsStale: Bool
    let metrics: [StatusDetailsMetric]
    let fanNote: String
    var speed: StatusDetailsSpeed = .unmeasured
    var quotaForecast: QuotaForecastSummary? = nil
    var quotaDetails: [StatusDetailsQuotaDetail] = []
    var quotaHeading = "账户额度"
    var localQuotaDetails: [StatusDetailsQuotaDetail] = []
    var quotaReadStatusText: String? = nil
    var magpieAccounts: [MagpieCodexAccount] = []
    var magpieSelectedAccountKey: String? = nil
    var magpieIssue: String? = nil
    var magpieReadStatusText = "等待读取 Magpie 缓存"

    static func == (lhs: StatusDetailsSnapshot, rhs: StatusDetailsSnapshot) -> Bool {
        lhs.modeLabel == rhs.modeLabel
            && lhs.quotaWindows == rhs.quotaWindows
            && lhs.quotaIsStale == rhs.quotaIsStale
            && lhs.quotaAwaitingReset == rhs.quotaAwaitingReset
            && lhs.quotaUpdatedText == rhs.quotaUpdatedText
            && lhs.tokenShortText == rhs.tokenShortText
            && lhs.tokenExactText == rhs.tokenExactText
            && lhs.tokenUpdatedText == rhs.tokenUpdatedText
            && lhs.tokenIsStale == rhs.tokenIsStale
            && lhs.metrics == rhs.metrics
            && lhs.fanNote == rhs.fanNote
            && lhs.speed.isMeasuring == rhs.speed.isMeasuring
            && lhs.speed.rows == rhs.speed.rows
            && lhs.speed.measuredAtText == rhs.speed.measuredAtText
            && lhs.quotaDetails == rhs.quotaDetails
            && lhs.quotaHeading == rhs.quotaHeading
            && lhs.localQuotaDetails == rhs.localQuotaDetails
            && lhs.quotaReadStatusText == rhs.quotaReadStatusText
            && lhs.magpieAccounts == rhs.magpieAccounts
            && lhs.magpieSelectedAccountKey == rhs.magpieSelectedAccountKey
            && lhs.magpieIssue == rhs.magpieIssue
            && lhs.magpieReadStatusText == rhs.magpieReadStatusText
            && forecastEqual(lhs.quotaForecast, rhs.quotaForecast)
    }

    private static func forecastEqual(_ lhs: QuotaForecastSummary?, _ rhs: QuotaForecastSummary?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.fiveHourRatePerHour == rhs.fiveHourRatePerHour
                && lhs.sevenDayRatePerHour == rhs.sevenDayRatePerHour
                && lhs.projectedRemainingAtReset == rhs.projectedRemainingAtReset
                && lhs.recommendedRatePerHour == rhs.recommendedRatePerHour
                && lhs.hasEnoughData == rhs.hasEnoughData
        default:
            return false
        }
    }
}

enum StatusDetailsPresentation {
    static func codexWindowTitle(durationMinutes: Int?) -> String? {
        switch durationMinutes {
        case 300: return "5 小时"
        case 10_080: return "7 天"
        default: return nil
        }
    }

    static func codexQuotaWindows(serverReading: AIToolQuotaReading?,
                                  serverScopeConfirmed: Bool,
                                  serverIssue: AIToolReadError? = nil,
                                  localReading: AIToolQuotaReading? = nil,
                                  localIsStale: Bool = false,
                                  now: Date) -> [StatusDetailsQuotaWindow] {
        let server = serverScopeConfirmed ? serverReading : nil
        let local: AIToolQuotaReading? = {
            guard let serverID = server?.accountID, !serverID.isEmpty,
                  let localReading, localReading.isLocalRecord, localReading.accountID == serverID else { return nil }
            return localReading
        }()
        let serverHasAnyReading = server?.windows.isEmpty == false

        return [(300, "5 小时"), (10_080, "7 天")].map { duration, title in
            let serverWindow = server?.windows.first { $0.windowDurationMinutes == duration }
            let localWindow = local?.windows.first { $0.windowDurationMinutes == duration }
            let serverAt = serverWindow?.observedAt ?? server?.collectedAt
            let localAt = localWindow?.observedAt ?? local?.collectedAt
            let serverExpired = serverWindow?.isExpired(at: now) == true
            let localExpired = localWindow?.isExpired(at: now) == true
            let serverFresh = serverIssue == nil && serverWindow != nil && !serverExpired
                && Self.isFresh(serverAt, within: 5 * 60, now: now)
            let localFresh = localWindow != nil && !localExpired && !localIsStale
                && Self.isFresh(localAt, within: 12 * 60 * 60, now: now)

            if let serverWindow, !serverExpired,
               localWindow == nil || serverFresh || !localFresh
                || (serverAt != nil && (localAt == nil || serverAt! >= localAt!)) {
                return .init(
                    title: title,
                    remainingPercent: Int(min(100, max(0, serverWindow.remainingPercent)).rounded()),
                    resetText: Self.codexResetText(serverWindow.resetsAt, now: now),
                    sourceLabel: "服务端",
                    isStale: !serverFresh,
                    sourceUpdatedText: Self.updatedText(serverAt, now: now)
                )
            }
            if let localWindow, !localExpired {
                return .init(
                    title: title,
                    remainingPercent: Int(min(100, max(0, localWindow.remainingPercent)).rounded()),
                    resetText: Self.codexResetText(localWindow.resetsAt, now: now),
                    sourceLabel: "本机记录",
                    isStale: !localFresh,
                    sourceUpdatedText: Self.updatedText(localAt, now: now)
                )
            }
            if serverExpired || localExpired {
                let useLocalExpired = localExpired && !serverExpired
                let updatedAt = useLocalExpired ? localAt : serverAt
                return .init(
                    title: title,
                    remainingPercent: nil,
                    resetText: "重置时间已到，额度待更新",
                    sourceLabel: useLocalExpired ? "本机记录" : "服务端",
                    isStale: true,
                    sourceUpdatedText: Self.updatedText(updatedAt, now: now),
                    awaitingReset: true
                )
            }
            if serverHasAnyReading {
                return .init(
                    title: title,
                    remainingPercent: nil,
                    resetText: "服务未提供此窗口",
                    sourceLabel: "服务端",
                    isStale: false,
                    sourceUpdatedText: Self.updatedText(server?.collectedAt, now: now)
                )
            }
            return .init(title: title, remainingPercent: nil, resetText: "重置时间未知")
        }
    }

    static func localCodexQuotaWindows(reading: AIToolQuotaReading?,
                                       isStale: Bool,
                                       awaitingReset: Bool,
                                       now: Date) -> [StatusDetailsQuotaWindow] {
        let local = reading?.isLocalRecord == true ? reading : nil
        let hasWindowRecords = local?.windows.isEmpty == false
        return [(300, "5 小时"), (10_080, "7 天")].map { duration, title in
            let window = local?.windows.first { $0.windowDurationMinutes == duration }
            let updatedAt = window?.observedAt ?? local?.collectedAt
            if let window, window.isExpired(at: now) {
                return .init(title: title, remainingPercent: nil,
                             resetText: "重置时间已到，额度待更新", sourceLabel: "本机记录",
                             isStale: true, sourceUpdatedText: Self.updatedText(updatedAt, now: now),
                             awaitingReset: true)
            }
            if let window {
                let fresh = !isStale && Self.isFresh(updatedAt, within: 12 * 60 * 60, now: now)
                return .init(title: title,
                             remainingPercent: Int(min(100, max(0, window.remainingPercent)).rounded()),
                             resetText: Self.codexResetText(window.resetsAt, now: now),
                             sourceLabel: "本机记录", isStale: !fresh,
                             sourceUpdatedText: Self.updatedText(updatedAt, now: now))
            }
            if awaitingReset {
                return .init(title: title, remainingPercent: nil,
                             resetText: "重置时间已到，额度待更新", sourceLabel: "本机记录",
                             isStale: true, sourceUpdatedText: Self.updatedText(updatedAt, now: now),
                             awaitingReset: true)
            }
            if hasWindowRecords {
                return .init(title: title, remainingPercent: nil,
                             resetText: "本机记录未包含此窗口", sourceLabel: "本机记录",
                             isStale: isStale, sourceUpdatedText: Self.updatedText(updatedAt, now: now))
            }
            return .init(title: title, remainingPercent: nil, resetText: "重置时间未知")
        }
    }

    static func localCodexQuotaDetails(_ windows: [StatusDetailsQuotaWindow]) -> [StatusDetailsQuotaDetail] {
        windows.map { window in
            let value: String
            if let percent = window.remainingPercent {
                value = "剩余 \(percent)% · \(StatusDetailsPresentation.quotaResetDisplayText(window.resetText))"
            } else {
                value = window.awaitingReset ? "额度待更新 · \(window.resetText)" : "暂无数据 · \(window.resetText)"
            }
            let freshness = window.sourceUpdatedText ?? "更新时间未知"
            let stale = window.isStale == true ? " · 历史记录" : ""
            return .init(title: "\(window.title) · 本机记录", value: value,
                         status: freshness + stale + " · 未与当前 CLI 账号关联")
        }
    }

    static func codexReadStatusText(isRefreshing: Bool, issue: AIToolReadError?) -> String? {
        if isRefreshing { return "正在读取 Codex 额度…" }
        return issue?.message
    }

    static func replacingQuotaWindow(_ replacement: StatusDetailsQuotaWindow,
                                     in windows: [StatusDetailsQuotaWindow]) -> [StatusDetailsQuotaWindow] {
        var result = windows
        if let index = result.firstIndex(where: { $0.title == replacement.title }) {
            result[index] = replacement
        } else {
            result.append(replacement)
        }
        return result
    }

    static func codexResetText(_ resetAt: Date?, now: Date) -> String {
        guard let resetAt else { return "重置时间未知" }
        guard resetAt > now else { return "重置时间已到，额度待更新" }
        let totalMinutes = max(0, Int(ceil(resetAt.timeIntervalSince(now) / 60)))
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60
        let countdown = days > 0 ? "\(days)天\(hours)时"
            : hours > 0 ? "\(hours)时\(minutes)分" : "\(minutes)分"
        return "重置于 \(countdown)"
    }

    private static func isFresh(_ date: Date?, within interval: TimeInterval, now: Date) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        return age >= -60 && age < interval
    }

    private static func updatedText(_ date: Date?, now: Date) -> String {
        guard let date else { return "更新时间未知" }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes == 0 { return "更新于刚刚" }
        if minutes < 60 { return "更新于\(minutes)分钟前" }
        if minutes < 24 * 60 { return "更新于\(minutes / 60)小时前" }
        return "更新于\(minutes / (24 * 60))天前"
    }

    static func quotaPercent(_ value: Int?) -> Int? {
        value.map { min(100, max(0, $0)) }
    }

    static func quotaText(_ value: Int?, stale: Bool, awaitingReset: Bool = false) -> String {
        guard let value = quotaPercent(value) else { return awaitingReset ? "额度待更新" : "暂无数据" }
        return stale ? "历史剩余 \(value)%，已过期" : "剩余 \(value)%"
    }

    static func quotaPrimaryText(_ value: Int?, stale: Bool) -> String {
        guard let value = quotaPercent(value) else { return "--" }
        return stale ? "\(value)%" : "剩余 \(value)%"
    }

    static func quotaSecondaryText(_ value: Int?, stale: Bool, awaitingReset: Bool) -> String {
        guard quotaPercent(value) != nil else { return awaitingReset ? "额度待更新" : "暂无数据" }
        return stale ? "历史额度，已过期" : ""
    }

    static func quotaResetDisplayText(_ text: String) -> String {
        var countdown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !countdown.isEmpty else { return "重置时间未知" }
        guard !countdown.contains("未知"), !countdown.contains("待更新"), !countdown.contains("未提供") else { return countdown }
        if countdown.hasPrefix("重置于") {
            countdown = String(countdown.dropFirst("重置于".count)).trimmingCharacters(in: .whitespaces)
        }
        if countdown.contains("后重置") { return countdown }
        if countdown.hasSuffix("后") { return "\(countdown)重置" }
        if countdown.contains("重置") { return countdown }
        return "\(countdown)后重置"
    }

    static func tokenCopyText(from exactText: String) -> String? {
        let digits = exactText.filter(\.isNumber)
        return digits.isEmpty ? nil : digits
    }

    static func tokenFreshnessText(updatedText: String, stale: Bool, hasValue: Bool) -> String? {
        if stale { return "数据已过期 · \(updatedText)" }
        if updatedText.contains("未知") { return updatedText }
        if !hasValue { return updatedText == "暂未采集" ? "尚未采集" : updatedText }
        return nil
    }

    static func speedMeasuredText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return "测于 \(formatter.string(from: date))"
    }

    static func quotaForecastRows(_ summary: QuotaForecastSummary?) -> [StatusDetailsQuotaForecastRow] {
        let unavailable = "暂无足够数据"
        guard let summary, summary.hasEnoughData else {
            return [
                StatusDetailsQuotaForecastRow(title: "5h 窗口消耗速度", value: unavailable),
                StatusDetailsQuotaForecastRow(title: "7d 窗口消耗速度", value: unavailable),
                StatusDetailsQuotaForecastRow(title: "预计 5h 重置时剩余百分比", value: unavailable),
                StatusDetailsQuotaForecastRow(title: "建议", value: unavailable),
            ]
        }

        let fiveHourRate = quotaForecastRateText(summary.fiveHourRatePerHour)
        let sevenDayRate = quotaForecastRateText(summary.sevenDayRatePerHour)
        let remaining = quotaForecastPercentText(summary.projectedRemainingAtReset)
        let recommendedRate = quotaForecastRateText(summary.recommendedRatePerHour)
        return [
            StatusDetailsQuotaForecastRow(title: "5h 窗口消耗速度", value: fiveHourRate),
            StatusDetailsQuotaForecastRow(title: "7d 窗口消耗速度", value: sevenDayRate),
            StatusDetailsQuotaForecastRow(title: "预计 5h 重置时剩余百分比", value: remaining),
            StatusDetailsQuotaForecastRow(
                title: "建议",
                value: recommendedRate == unavailable
                    ? unavailable
                    : "按 \(recommendedRate) 消耗，可在重置前用完 90% 额度"
            ),
        ]
    }

    private static func quotaForecastRateText(_ value: Double) -> String {
        quotaForecastNumberText(value, suffix: "%/小时")
    }

    private static func quotaForecastPercentText(_ value: Double) -> String {
        quotaForecastNumberText(value, suffix: "%")
    }

    private static func quotaForecastNumberText(_ value: Double, suffix: String) -> String {
        guard value.isFinite else { return "暂无足够数据" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return "\(formatter.string(from: NSNumber(value: value)) ?? "0.0")\(suffix)"
    }

    static func shortTokenText(_ value: Int64?) -> String {
        guard let value else { return "--" }
        let tokens = max(0, value)
        if tokens >= 100_000_000 { return String(format: "%.1f亿", Double(tokens) / 100_000_000) }
        if tokens >= 10_000 { return "\(Int((Double(tokens) / 10_000).rounded()))万" }
        if tokens >= 1_000 { return "\(Int((Double(tokens) / 1_000).rounded()))k" }
        return String(tokens)
    }

    static func exactTokenText(_ value: Int64?) -> String {
        guard let value else { return "暂无数据" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: max(0, value))) ?? String(max(0, value))
    }
}

@MainActor
final class StatusDetailsPopoverController: NSObject, NSPopoverDelegate {
    private let popover: NSPopover
    var onVisibilityChange: ((Bool) -> Void)?
    private let contentController: StatusDetailsViewController
    private var escapeMonitor: Any?
    private var outsideClickMonitor: Any?
    private var dismissalObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var onMore: (() -> Void)?
    var onPerformanceDetails: (() -> Void)?
    var onDisplaySettings: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onMeasureSpeed: (() -> Void)?
    var onSelectMagpieAccount: ((String) -> Void)?
    var onRefreshMagpieAll: (() -> Void)?
    var onRefreshMagpieAccount: ((String) -> Void)?
    var onExpandOtherToolQuotas: (() -> Void)?
    var onRefreshOtherToolQuotas: (() -> Void)?
    var onFreshnessTick: (() -> Void)?
    private var maximumContentHeight: CGFloat = 640
    private var freshnessTimer: Timer?

    init(snapshot: StatusDetailsSnapshot, popover: NSPopover? = nil) {
        self.popover = popover ?? NSPopover()
        contentController = StatusDetailsViewController(snapshot: snapshot)
        super.init()
        self.popover.contentViewController = contentController
        self.popover.contentSize = NSSize(width: StatusDetailsLayout.panelWidth, height: 560)
        self.popover.behavior = .transient
        self.popover.animates = true
        self.popover.delegate = self
        contentController.onMore = { [weak self] in
            self?.close()
            self?.onMore?()
        }
        contentController.onPerformanceDetails = { [weak self] in
            self?.close()
            self?.onPerformanceDetails?()
        }
        contentController.onDisplaySettings = { [weak self] in
            self?.close()
            self?.onDisplaySettings?()
        }
        contentController.onRefresh = { [weak self] in self?.onRefresh?() }
        contentController.onMeasureSpeed = { [weak self] in self?.onMeasureSpeed?() }
        contentController.onSelectMagpieAccount = { [weak self] key in self?.onSelectMagpieAccount?(key) }
        contentController.onRefreshMagpieAll = { [weak self] in self?.onRefreshMagpieAll?() }
        contentController.onRefreshMagpieAccount = { [weak self] key in self?.onRefreshMagpieAccount?(key) }
        contentController.onExpandOtherToolQuotas = { [weak self] in self?.onExpandOtherToolQuotas?() }
        contentController.onRefreshOtherToolQuotas = { [weak self] in self?.onRefreshOtherToolQuotas?() }
    }

    var isShown: Bool { popover.isShown }

    nonisolated static func isEscapeKeyCode(_ keyCode: UInt16) -> Bool {
        keyCode == 53
    }

    nonisolated static let outsideClickEventMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    nonisolated static func shouldCloseForOutsideEvent(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return true
        default: return false
        }
    }

    nonisolated static let dismissalNotificationNames: [Notification.Name] = [
        NSWorkspace.activeSpaceDidChangeNotification,
        NSApplication.didResignActiveNotification,
    ]

    nonisolated static func shouldCloseForNotification(_ name: Notification.Name) -> Bool {
        dismissalNotificationNames.contains(name)
    }

    var hasActiveDismissalObservers: Bool {
        outsideClickMonitor != nil || !dismissalObservers.isEmpty
    }

    var hasActiveEscapeMonitor: Bool { escapeMonitor != nil }

    func update(_ snapshot: StatusDetailsSnapshot) {
        contentController.update(snapshot)
        guard popover.isShown else { return }
        let height = contentController.preferredContentHeight(maxHeight: maximumContentHeight)
        if abs(popover.contentSize.height - height) > 0.5 {
            popover.contentSize = NSSize(width: StatusDetailsLayout.panelWidth, height: height)
        }
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            show(relativeTo: button)
        }
    }

    func show(relativeTo button: NSView) {
        guard !popover.isShown else { return }
        let visibleHeight = button.window?.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 720
        let maxHeight = min(640, max(360, visibleHeight - 80))
        maximumContentHeight = maxHeight
        popover.contentSize = NSSize(
            width: StatusDetailsLayout.panelWidth,
            height: contentController.preferredContentHeight(maxHeight: maxHeight)
        )
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        contentController.scrollToTop()
        startFreshnessTimer()
        installEscapeMonitor()
        installDismissalObservers()
    }

    func close() {
        removeDismissalObservers()
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func popoverDidShow(_ notification: Notification) {
        onVisibilityChange?(true)
    }

    func popoverDidClose(_ notification: Notification) {
        onVisibilityChange?(false)
        stopFreshnessTimer()
        removeEscapeMonitor()
        removeDismissalObservers()
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isEscapeKeyCode(event.keyCode), self?.popover.isShown == true else { return event }
            self?.close()
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    private func installDismissalObservers() {
        removeDismissalObservers()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.outsideClickEventMask) { [weak self] event in
            guard Self.shouldCloseForOutsideEvent(event.type) else { return }
            Task { @MainActor [weak self] in self?.closeFromDismissalSignal() }
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let defaultCenter = NotificationCenter.default
        for name in Self.dismissalNotificationNames {
            let center = name == NSWorkspace.activeSpaceDidChangeNotification ? workspaceCenter : defaultCenter
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard Self.shouldCloseForNotification(notification.name) else { return }
                Task { @MainActor [weak self] in self?.closeFromDismissalSignal() }
            }
            dismissalObservers.append((center: center, token: token))
        }
    }

    private func removeDismissalObservers() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        for observer in dismissalObservers {
            observer.center.removeObserver(observer.token)
        }
        dismissalObservers.removeAll()
    }

    private func startFreshnessTimer() {
        stopFreshnessTimer()
        freshnessTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.contentController.refreshPresentationClock()
                self.onFreshnessTick?()
            }
        }
    }

    private func stopFreshnessTimer() {
        freshnessTimer?.invalidate()
        freshnessTimer = nil
    }

    private func closeFromDismissalSignal() {
        guard popover.isShown else {
            removeDismissalObservers()
            return
        }
        close()
    }
}

@MainActor
final class StatusDetailsViewController: NSViewController {
    private let brandLabel = NSTextField(labelWithString: "GoodBar")
    private let modeLabel = NSTextField(labelWithString: "")
    private let quotaCards = [StatusDetailsQuotaCard(title: "5 小时"), StatusDetailsQuotaCard(title: "7 天")]
    private var legacyQuotaRow: NSStackView?
    private let magpieAccountsStack = NSStackView()
    private let magpieSelectionButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let magpieReadStatus = NSTextField(labelWithString: "等待读取 Magpie 缓存")
    private let magpieRefreshAllButton = NSButton(title: "刷新全部 Codex", target: nil, action: nil)
    private var magpieAccountRows: [String: (title: NSTextField, cards: [StatusDetailsQuotaCard], group: NSStackView)] = [:]
    private var magpieAccountRefreshButtons: [String: NSButton] = [:]
    private let quotaFreshness = NSTextField(labelWithString: "")
    private let quotaDetailsStack = NSStackView()
    private let quotaDetailsToggle = NSButton(checkboxWithTitle: "其他工具额度", target: nil, action: nil)
    private let quotaDetailsRefreshButton = NSButton(title: "刷新其他工具", target: nil, action: nil)
    private var otherQuotaDetailsExpanded = false
    private let localQuotaDetailsStack = NSStackView()
    private var quotaDetailsGroup: NSStackView?
    private var localQuotaDetailsGroup: NSStackView?
    private var quotaHeadingLabel: NSTextField?
    private let tokenValue = NSButton(title: "--", target: nil, action: nil)
    private let tokenFreshness = NSTextField(wrappingLabelWithString: "")
    private let tokenCopyFeedback = NSTextField(labelWithString: "")
    private let speedCard = StatusDetailsSpeedCard()
    private let quotaForecastCard = StatusDetailsQuotaForecastCard()
    private let fanNoteLabel = NSTextField(wrappingLabelWithString: "")
    private let contentStack = StatusDetailsDocumentStackView()
    private let metricsStack = NSStackView()
    private var metricsHeading: NSTextField?
    private var quotaForecastHeading: NSTextField?
    private var metricsCard: StatusDetailsCardView?
    private let scrollView = NSScrollView()
    private let footerStack = NSStackView()
    private let moreButton = NSButton(title: "更多", target: nil, action: nil)
    private let detailsButton = NSButton(title: "性能详情", target: nil, action: nil)
    private let settingsButton = NSButton(title: "显示设置", target: nil, action: nil)
    private let refreshButton = NSButton(title: "刷新", target: nil, action: nil)
    private let opaquePreviewBackground: Bool
    private var documentWidthConstraint: NSLayoutConstraint?
    private var snapshot: StatusDetailsSnapshot
    private var renderedSnapshot: StatusDetailsSnapshot?
    private var tokenCopyFeedbackGeneration = 0
    var onMore: (() -> Void)?
    var onPerformanceDetails: (() -> Void)?
    var onDisplaySettings: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onMeasureSpeed: (() -> Void)?
    var onCopyToken: ((String) -> Void)?
    var onSelectMagpieAccount: ((String) -> Void)?
    var onRefreshMagpieAll: (() -> Void)?
    var onRefreshMagpieAccount: ((String) -> Void)?
    var onExpandOtherToolQuotas: (() -> Void)?
    var onRefreshOtherToolQuotas: (() -> Void)?

    init(snapshot: StatusDetailsSnapshot, opaquePreviewBackground: Bool = false) {
        self.snapshot = snapshot
        self.opaquePreviewBackground = opaquePreviewBackground
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = StatusDetailsPopoverRootView(opaquePreviewBackground: opaquePreviewBackground)
        if opaquePreviewBackground {
            root.material = .contentBackground
            root.blendingMode = .withinWindow
            root.state = .inactive
            root.wantsLayer = true
            root.layer?.isOpaque = true
            root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        } else {
            root.material = .popover
            root.blendingMode = .behindWindow
            root.state = .active
        }
        root.setAccessibilityLabel("GoodBar 状态详情")
        root.onLayout = { [weak self] in self?.updateDocumentFrame() }
        view = root

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.identifier = NSUserInterfaceItemIdentifier("details.scrollView")
        root.addSubview(scrollView)
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footerStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -StatusDetailsLayout.scrollToFooterGap),
            footerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: StatusDetailsLayout.horizontalMargin),
            footerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -StatusDetailsLayout.horizontalMargin),
            footerStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -StatusDetailsLayout.footerBottomInset),
            footerStack.heightAnchor.constraint(equalToConstant: StatusDetailsLayout.footerHeight),
        ])

        let content = contentStack
        content.orientation = .vertical
        content.alignment = .leading
        content.distribution = .fill
        content.spacing = StatusDetailsLayout.headingSpacing
        content.edgeInsets = NSEdgeInsets(
            top: StatusDetailsLayout.topInset,
            left: StatusDetailsLayout.horizontalMargin,
            bottom: StatusDetailsLayout.documentBottomInset,
            right: StatusDetailsLayout.horizontalMargin
        )
        content.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = content
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewFrameChanged),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        let widthConstraint = content.widthAnchor.constraint(equalToConstant: StatusDetailsLayout.panelWidth)
        widthConstraint.isActive = true
        documentWidthConstraint = widthConstraint

        brandLabel.font = .systemFont(ofSize: 17, weight: .bold)
        brandLabel.identifier = NSUserInterfaceItemIdentifier("details.brand")
        brandLabel.setAccessibilityLabel("GoodBar")
        modeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        modeLabel.textColor = .labelColor
        modeLabel.identifier = NSUserInterfaceItemIdentifier("details.mode")
        modeLabel.alignment = .center
        modeLabel.setContentHuggingPriority(.required, for: .horizontal)
        let modeBadge = StatusDetailsBadgeBackground()
        modeBadge.addSubview(modeLabel)
        modeLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            modeLabel.leadingAnchor.constraint(equalTo: modeBadge.leadingAnchor, constant: 8),
            modeLabel.trailingAnchor.constraint(equalTo: modeBadge.trailingAnchor, constant: -8),
            modeLabel.topAnchor.constraint(equalTo: modeBadge.topAnchor, constant: 3),
            modeLabel.bottomAnchor.constraint(equalTo: modeBadge.bottomAnchor, constant: -3),
        ])
        modeBadge.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let header = NSStackView(views: [brandLabel, flexibleSpacer(), modeBadge])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.heightAnchor.constraint(equalToConstant: 26).isActive = true
        addBodyRow(header, spacingAfter: StatusDetailsLayout.sectionSpacing - 4)

        quotaFreshness.font = .systemFont(ofSize: 11)
        quotaFreshness.textColor = .labelColor
        quotaFreshness.alignment = .right
        quotaFreshness.lineBreakMode = .byTruncatingTail
        quotaFreshness.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        quotaFreshness.identifier = NSUserInterfaceItemIdentifier("details.quotaFreshness")
        let quotaHeadingLabel = sectionHeading(snapshot.quotaHeading)
        quotaHeadingLabel.identifier = NSUserInterfaceItemIdentifier("details.quotaHeading")
        self.quotaHeadingLabel = quotaHeadingLabel
        let quotaHeading = NSStackView(views: [quotaHeadingLabel, flexibleSpacer(), quotaFreshness])
        quotaHeading.orientation = .horizontal
        quotaHeading.alignment = .lastBaseline
        quotaHeading.spacing = 8
        addBodyRow(quotaHeading)
        let quotaRow = NSStackView(views: quotaCards)
        quotaRow.orientation = .horizontal
        quotaRow.distribution = .fillEqually
        quotaRow.alignment = .top
        quotaRow.spacing = StatusDetailsLayout.cardSpacing
        legacyQuotaRow = quotaRow
        quotaCards[0].heightAnchor.constraint(equalTo: quotaCards[1].heightAnchor).isActive = true
        addBodyRow(quotaRow, spacingAfter: StatusDetailsLayout.sectionSpacing)

        magpieAccountsStack.orientation = .vertical
        magpieAccountsStack.alignment = .leading
        magpieAccountsStack.spacing = StatusDetailsLayout.cardSpacing
        magpieAccountsStack.identifier = NSUserInterfaceItemIdentifier("magpie.accounts")
        magpieSelectionButton.identifier = NSUserInterfaceItemIdentifier("magpie.statusBarAccountSelection")
        magpieSelectionButton.target = self
        magpieSelectionButton.action = #selector(selectMagpieAccount(_:))
        magpieSelectionButton.setAccessibilityLabel("菜单栏显示账号")
        magpieReadStatus.font = .systemFont(ofSize: 10)
        magpieReadStatus.textColor = .labelColor
        magpieReadStatus.identifier = NSUserInterfaceItemIdentifier("magpie.readStatus")
        let selectionLabel = NSTextField(labelWithString: "菜单栏显示")
        selectionLabel.font = .systemFont(ofSize: 11, weight: .medium)
        let selectionRow = NSStackView(views: [selectionLabel, magpieSelectionButton])
        selectionRow.orientation = .horizontal
        selectionRow.alignment = .centerY
        selectionRow.spacing = 8
        selectionRow.identifier = NSUserInterfaceItemIdentifier("magpie.statusBarAccountRow")
        magpieAccountsStack.addArrangedSubview(selectionRow)
        magpieAccountsStack.addArrangedSubview(magpieReadStatus)
        magpieRefreshAllButton.target = self
        magpieRefreshAllButton.action = #selector(refreshAllMagpieAccounts)
        magpieRefreshAllButton.identifier = NSUserInterfaceItemIdentifier("magpie.refreshAll")
        magpieAccountsStack.addArrangedSubview(magpieRefreshAllButton)
        addBodyRow(magpieAccountsStack, spacingAfter: StatusDetailsLayout.sectionSpacing)

        quotaDetailsToggle.target = self
        quotaDetailsToggle.action = #selector(toggleOtherToolQuotas(_:))
        quotaDetailsToggle.state = .off
        quotaDetailsToggle.identifier = NSUserInterfaceItemIdentifier("quota.details.toggle")
        quotaDetailsRefreshButton.target = self
        quotaDetailsRefreshButton.action = #selector(refreshOtherToolQuotas)
        quotaDetailsRefreshButton.identifier = NSUserInterfaceItemIdentifier("quota.details.refresh")
        quotaDetailsRefreshButton.isHidden = true
        quotaDetailsStack.orientation = .vertical
        quotaDetailsStack.alignment = .leading
        quotaDetailsStack.spacing = 5
        quotaDetailsStack.identifier = NSUserInterfaceItemIdentifier("quota.details.rows")
        quotaDetailsStack.isHidden = true
        let detailsHeader = NSStackView(views: [quotaDetailsToggle, flexibleSpacer(), quotaDetailsRefreshButton])
        detailsHeader.orientation = .horizontal
        detailsHeader.alignment = .centerY
        detailsHeader.spacing = 8
        let detailsGroup = NSStackView(views: [detailsHeader, quotaDetailsStack])
        detailsGroup.orientation = .vertical
        detailsGroup.alignment = .leading
        detailsGroup.spacing = 5
        detailsGroup.identifier = NSUserInterfaceItemIdentifier("quota.details.group")
        quotaDetailsGroup = detailsGroup
        addBodyRow(detailsGroup)

        let localQuotaHeading = sectionHeading("Codex 本机记录 · 未与当前 CLI 账号关联")
        localQuotaHeading.identifier = NSUserInterfaceItemIdentifier("details.localQuotaHeading")
        localQuotaDetailsStack.orientation = .vertical
        localQuotaDetailsStack.alignment = .leading
        localQuotaDetailsStack.spacing = 5
        localQuotaDetailsStack.identifier = NSUserInterfaceItemIdentifier("quota.local.rows")
        let localQuotaGroup = NSStackView(views: [localQuotaHeading, localQuotaDetailsStack])
        localQuotaGroup.orientation = .vertical
        localQuotaGroup.alignment = .leading
        localQuotaGroup.spacing = 5
        localQuotaGroup.identifier = NSUserInterfaceItemIdentifier("quota.local.group")
        localQuotaDetailsGroup = localQuotaGroup
        addBodyRow(localQuotaGroup)

        let tokenHeading = sectionHeading("今日 Token")
        addBodyRow(tokenHeading)
        let tokenDetails = NSStackView(views: [tokenFreshness, tokenCopyFeedback])
        tokenDetails.orientation = .vertical
        tokenDetails.alignment = .leading
        tokenDetails.spacing = 3
        let tokenStack = NSStackView(views: [tokenValue, tokenDetails])
        tokenStack.orientation = .horizontal
        tokenStack.alignment = .centerY
        tokenStack.spacing = 12
        tokenDetails.identifier = NSUserInterfaceItemIdentifier("details.tokenDetails")
        tokenValue.font = .systemFont(ofSize: 24, weight: .semibold)
        tokenValue.isBordered = false
        tokenValue.bezelStyle = .recessed
        tokenValue.focusRingType = .default
        tokenValue.alignment = .left
        tokenValue.target = self
        tokenValue.action = #selector(copyExactToken)
        tokenValue.setContentHuggingPriority(.required, for: .horizontal)
        tokenValue.setContentCompressionResistancePriority(.required, for: .horizontal)
        tokenValue.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        tokenValue.widthAnchor.constraint(lessThanOrEqualToConstant: 224).isActive = true
        tokenValue.identifier = NSUserInterfaceItemIdentifier("details.tokenValue")
        tokenValue.toolTip = "点击复制完整 Token 数"
        tokenFreshness.font = .systemFont(ofSize: 11)
        tokenFreshness.textColor = .labelColor
        tokenFreshness.maximumNumberOfLines = 2
        tokenFreshness.lineBreakMode = .byWordWrapping
        tokenFreshness.identifier = NSUserInterfaceItemIdentifier("details.tokenFreshness")
        tokenCopyFeedback.font = .systemFont(ofSize: 11)
        tokenCopyFeedback.textColor = .labelColor
        tokenCopyFeedback.identifier = NSUserInterfaceItemIdentifier("details.tokenCopyFeedback")
        tokenCopyFeedback.setAccessibilityLabel("已复制完整 Token 数")
        tokenDetails.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let minimumDetailsWidth = tokenDetails.widthAnchor.constraint(greaterThanOrEqualToConstant: 112)
        minimumDetailsWidth.priority = .defaultHigh
        minimumDetailsWidth.isActive = true
        tokenFreshness.widthAnchor.constraint(equalTo: tokenDetails.widthAnchor).isActive = true
        tokenCopyFeedback.widthAnchor.constraint(equalTo: tokenDetails.widthAnchor).isActive = true
        tokenStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        let tokenCard = StatusDetailsCardView(content: tokenStack)
        addBodyRow(tokenCard, spacingAfter: StatusDetailsLayout.sectionSpacing)
        tokenDetails.widthAnchor.constraint(lessThanOrEqualTo: tokenStack.widthAnchor, constant: -108).isActive = true

        speedCard.onMeasure = { [weak self] in self?.onMeasureSpeed?() }
        addBodyRow(speedCard, spacingAfter: StatusDetailsLayout.sectionSpacing)

        let forecastHeading = sectionHeading("本机历史趋势")
        quotaForecastHeading = forecastHeading
        addBodyRow(forecastHeading)
        addBodyRow(quotaForecastCard, spacingAfter: StatusDetailsLayout.sectionSpacing)

        let systemHeading = sectionHeading("系统概览")
        metricsHeading = systemHeading
        addBodyRow(systemHeading)
        metricsStack.orientation = .vertical
        metricsStack.alignment = .leading
        metricsStack.spacing = 8
        metricsStack.identifier = NSUserInterfaceItemIdentifier("details.metrics")
        fanNoteLabel.font = .systemFont(ofSize: 11)
        fanNoteLabel.textColor = .labelColor
        fanNoteLabel.lineBreakMode = .byWordWrapping
        fanNoteLabel.cell?.truncatesLastVisibleLine = true
        fanNoteLabel.maximumNumberOfLines = 2
        fanNoteLabel.preferredMaxLayoutWidth = StatusDetailsLayout.cardInnerWidth
        fanNoteLabel.identifier = NSUserInterfaceItemIdentifier("details.fanNote")
        let overviewStack = NSStackView(views: [metricsStack, fanNoteLabel])
        overviewStack.orientation = .vertical
        overviewStack.alignment = .leading
        overviewStack.spacing = 8
        let systemCard = StatusDetailsCardView(content: overviewStack)
        metricsCard = systemCard
        addBodyRow(systemCard)
        metricsStack.widthAnchor.constraint(equalTo: overviewStack.widthAnchor).isActive = true
        fanNoteLabel.widthAnchor.constraint(equalTo: overviewStack.widthAnchor).isActive = true

        footerStack.orientation = .horizontal
        footerStack.distribution = .fill
        footerStack.alignment = .centerY
        footerStack.spacing = StatusDetailsLayout.controlSpacing
        for (button, identifier, symbol, accessibility, action, iconOnly) in [
            (detailsButton, "details.performance", "chart.xyaxis.line", "打开性能详情", #selector(openPerformanceDetails), false),
            (settingsButton, "details.displaySettings", "slider.horizontal.3", "打开显示设置", #selector(openDisplaySettings), false),
            (refreshButton, "details.refresh", "arrow.clockwise", "刷新状态", #selector(refreshData), true),
            (moreButton, "details.more", "ellipsis", "打开完整菜单和诊断选项", #selector(showMore), true),
        ] {
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibility)
            button.imagePosition = iconOnly ? .imageOnly : .imageLeading
            if iconOnly { button.title = "" }
            button.bezelStyle = .rounded
            button.controlSize = .regular
            button.imageHugsTitle = true
            button.target = self
            button.action = action
            button.focusRingType = .default
            button.toolTip = accessibility
            button.setAccessibilityLabel(accessibility)
            if iconOnly {
                button.widthAnchor.constraint(equalToConstant: StatusDetailsLayout.iconButtonWidth).isActive = true
            }
        }
        [detailsButton, settingsButton, refreshButton, moreButton].forEach(footerStack.addArrangedSubview)
        detailsButton.widthAnchor.constraint(equalTo: settingsButton.widthAnchor).isActive = true

        update(snapshot)
    }

    func update(_ snapshot: StatusDetailsSnapshot) {
        self.snapshot = snapshot
        guard isViewLoaded else { return }
        guard renderedSnapshot != snapshot else { return }
        renderedSnapshot = snapshot
        modeLabel.stringValue = snapshot.modeLabel
        quotaHeadingLabel?.stringValue = snapshot.quotaHeading
        let hasMagpieAccounts = !snapshot.magpieAccounts.isEmpty
        quotaHeadingLabel?.isHidden = hasMagpieAccounts
        quotaFreshness.isHidden = hasMagpieAccounts
        legacyQuotaRow?.isHidden = hasMagpieAccounts
        if let readStatus = snapshot.quotaReadStatusText {
            quotaFreshness.stringValue = readStatus
        } else if snapshot.quotaAwaitingReset {
            quotaFreshness.stringValue = "额度待更新，窗口已结束，等待新数据"
        } else if snapshot.quotaIsStale {
            quotaFreshness.stringValue = "历史额度数据，\(snapshot.quotaUpdatedText)"
        } else if snapshot.quotaWindows.allSatisfy({ $0.remainingPercent == nil }) {
            quotaFreshness.stringValue = snapshot.quotaUpdatedText == "暂未获取数据"
                ? "尚未获取额度数据"
                : snapshot.quotaUpdatedText
        } else {
            quotaFreshness.stringValue = snapshot.magpieIssue ?? snapshot.magpieReadStatusText
        }
        quotaFreshness.toolTip = quotaFreshness.stringValue
        updateMagpieAccounts(snapshot.magpieAccounts, selectedKey: snapshot.magpieSelectedAccountKey,
                             statusText: snapshot.magpieReadStatusText)
        for (index, card) in quotaCards.enumerated() {
            let title = index < 2 ? ["5 小时", "7 天"][index] : "额度"
            let window = snapshot.quotaWindows.first(where: { $0.title == title })
            card.update(
                title: title,
                percent: window?.remainingPercent,
                resetText: window?.resetText ?? "重置时间未知",
                stale: (window?.isStale ?? snapshot.quotaIsStale) && window?.remainingPercent != nil,
                sourceLabel: window?.sourceLabel,
                sourceUpdatedText: window?.sourceUpdatedText,
                awaitingReset: window?.awaitingReset ?? snapshot.quotaAwaitingReset
            )
        }
        updateQuotaDetails(snapshot.localQuotaDetails, in: localQuotaDetailsStack, identifierPrefix: "quota.local")
        localQuotaDetailsGroup?.isHidden = snapshot.localQuotaDetails.isEmpty
        updateQuotaDetails(snapshot.quotaDetails, in: quotaDetailsStack, identifierPrefix: "quota.details")
        quotaDetailsGroup?.isHidden = false
        tokenValue.title = snapshot.tokenShortText
        let copyText = StatusDetailsPresentation.tokenCopyText(from: snapshot.tokenExactText)
        tokenValue.isEnabled = copyText != nil
        tokenValue.setAccessibilityLabel(copyText == nil
            ? "今日 Token 暂无可复制数据"
            : "复制完整 Token 数，当前显示 \(snapshot.tokenShortText)")
        tokenValue.setAccessibilityHelp(copyText == nil ? "Token 数据尚未获取" : "按下以复制完整十进制 Token 数")
        tokenFreshness.stringValue = StatusDetailsPresentation.tokenFreshnessText(
            updatedText: snapshot.tokenUpdatedText,
            stale: snapshot.tokenIsStale,
            hasValue: copyText != nil
        ) ?? ""
        tokenFreshness.isHidden = tokenFreshness.stringValue.isEmpty
        tokenCopyFeedback.stringValue = ""
        tokenCopyFeedback.isHidden = true
        tokenValue.contentTintColor = .labelColor
        speedCard.update(snapshot.speed)
        quotaForecastCard.update(snapshot.quotaForecast)
        for view in metricsStack.arrangedSubviews { metricsStack.removeArrangedSubview(view); view.removeFromSuperview() }
        if !snapshot.metrics.isEmpty {
            let metrics = Array(snapshot.metrics.prefix(4))
            for start in stride(from: 0, to: metrics.count, by: 2) {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .top
                row.distribution = .fillEqually
                row.spacing = 12
                for metric in metrics[start..<min(start + 2, metrics.count)] {
                    let symbol = NSImageView(image: NSImage(
                        systemSymbolName: metric.symbol,
                        accessibilityDescription: metric.accessibilityLabel
                    ) ?? NSImage())
                    symbol.contentTintColor = .secondaryLabelColor
                    symbol.widthAnchor.constraint(equalToConstant: 14).isActive = true
                    symbol.heightAnchor.constraint(equalToConstant: 14).isActive = true
                    let title = NSTextField(labelWithString: metric.title)
                    title.font = .systemFont(ofSize: 11, weight: .medium)
                    title.textColor = .labelColor
                    let titleRow = NSStackView(views: [symbol, title])
                    titleRow.orientation = .horizontal
                    titleRow.alignment = .centerY
                    titleRow.spacing = 5
                    let value = NSTextField(wrappingLabelWithString: metric.value)
                    value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
                    value.textColor = .labelColor
                    value.lineBreakMode = .byCharWrapping
                    value.maximumNumberOfLines = 3
                    value.preferredMaxLayoutWidth = (StatusDetailsLayout.cardInnerWidth - 12) / 2
                    value.toolTip = metric.accessibilityLabel
                    let item = NSStackView(views: [titleRow, value])
                    item.orientation = .vertical
                    item.alignment = .leading
                    item.spacing = 3
                    item.setContentHuggingPriority(.defaultLow, for: .horizontal)
                    item.setAccessibilityElement(true)
                    item.setAccessibilityLabel(metric.accessibilityLabel)
                    item.toolTip = metric.accessibilityLabel
                    row.addArrangedSubview(item)
                }
                metricsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: metricsStack.widthAnchor).isActive = true
            }
        }
        metricsHeading?.isHidden = snapshot.metrics.isEmpty
        metricsCard?.isHidden = snapshot.metrics.isEmpty
        quotaForecastHeading?.isHidden = snapshot.quotaForecast == nil
        quotaForecastCard.isHidden = snapshot.quotaForecast == nil
        fanNoteLabel.stringValue = snapshot.fanNote
        fanNoteLabel.toolTip = snapshot.fanNote
        updateDocumentFrame()
    }

    private func updateMagpieAccounts(_ accounts: [MagpieCodexAccount], selectedKey: String?, statusText: String) {
        magpieReadStatus.stringValue = statusText
        magpieSelectionButton.removeAllItems()
        for account in accounts {
            magpieSelectionButton.addItem(withTitle: account.displayName)
            magpieSelectionButton.lastItem?.representedObject = account.stableKey
        }
        if let selectedKey, let index = accounts.firstIndex(where: { $0.stableKey == selectedKey }) {
            magpieSelectionButton.selectItem(at: index)
        } else if !accounts.isEmpty {
            magpieSelectionButton.selectItem(at: 0)
        }
        magpieSelectionButton.isHidden = accounts.isEmpty
        magpieSelectionButton.superview?.isHidden = accounts.isEmpty
        let keys = Set(accounts.map(\.stableKey))
        for key in magpieAccountRows.keys where !keys.contains(key) {
            guard let row = magpieAccountRows.removeValue(forKey: key) else { continue }
            magpieAccountRefreshButtons.removeValue(forKey: key)
            magpieAccountsStack.removeArrangedSubview(row.group)
            row.group.removeFromSuperview()
        }
        for account in accounts {
            let entry: (title: NSTextField, cards: [StatusDetailsQuotaCard], group: NSStackView)
            if let old = magpieAccountRows[account.stableKey] {
                entry = old
            } else {
                let heading = NSTextField(labelWithString: account.displayName)
                heading.font = .systemFont(ofSize: 12, weight: .semibold)
                heading.identifier = NSUserInterfaceItemIdentifier("magpie.account.\(account.stableKey).title")
                let refresh = NSButton(title: "刷新", target: self, action: #selector(refreshMagpieAccount(_:)))
                refresh.identifier = NSUserInterfaceItemIdentifier("magpie.refresh.\(account.stableKey)")
                magpieAccountRefreshButtons[account.stableKey] = refresh
                let headingRow = NSStackView(views: [heading, flexibleSpacer(), refresh])
                headingRow.orientation = .horizontal
                headingRow.alignment = .centerY
                headingRow.spacing = 6
                let cards = [StatusDetailsQuotaCard(title: "5 小时"), StatusDetailsQuotaCard(title: "7 天")]
                let cardsRow = NSStackView(views: cards)
                cardsRow.orientation = .horizontal
                cardsRow.distribution = .fillEqually
                cardsRow.alignment = .top
                cardsRow.spacing = StatusDetailsLayout.cardSpacing
                let group = NSStackView(views: [headingRow, cardsRow])
                group.orientation = .vertical
                group.alignment = .leading
                group.spacing = 5
                group.identifier = NSUserInterfaceItemIdentifier("magpie.account.\(account.stableKey)")
                magpieAccountsStack.addArrangedSubview(group)
                group.widthAnchor.constraint(equalTo: magpieAccountsStack.widthAnchor).isActive = true
                entry = (heading, cards, group)
                magpieAccountRows[account.stableKey] = entry
            }
            entry.title.stringValue = account.displayName + (account.issue.map { " · \($0)" } ?? "")
            for (index, duration) in [300, 10_080].enumerated() {
                let value = account.windows.first { $0.durationMinutes == duration }
                let title = duration == 300 ? "5 小时" : "7 天"
                entry.cards[index].update(
                    title: title,
                    percent: value.map { Int($0.remainingPercent.rounded()) },
                    resetText: value?.resetsAt.map { "重置于" + StatusDetailsPresentation.codexResetText($0, now: Date()) } ?? "重置时间未知",
                    stale: value?.isStale() ?? true,
                    sourceLabel: "Magpie",
                    sourceUpdatedText: value.map { "更新于" + $0.observedAt.formatted(.dateTime.month().day().hour().minute()) },
                    awaitingReset: value?.resetsAt.map { $0 <= Date() } ?? false
                )
                entry.cards[index].identifier = NSUserInterfaceItemIdentifier(
                    "magpie.account.\(account.stableKey).window.\(duration)"
                )
            }
        }
        magpieAccountsStack.isHidden = accounts.isEmpty
    }

    @objc private func selectMagpieAccount(_ sender: NSPopUpButton) {
        guard let key = sender.selectedItem?.representedObject as? String else { return }
        onSelectMagpieAccount?(key)
    }

    @objc private func refreshAllMagpieAccounts() { onRefreshMagpieAll?() }

    @objc private func refreshMagpieAccount(_ sender: NSButton) {
        guard let identifier = sender.identifier?.rawValue,
              identifier.hasPrefix("magpie.refresh.") else { return }
        onRefreshMagpieAccount?(String(identifier.dropFirst("magpie.refresh.".count)))
    }

    @objc private func toggleOtherToolQuotas(_ sender: NSButton) {
        otherQuotaDetailsExpanded = sender.state == .on
        quotaDetailsStack.isHidden = !otherQuotaDetailsExpanded
        quotaDetailsRefreshButton.isHidden = !otherQuotaDetailsExpanded
        if otherQuotaDetailsExpanded { onExpandOtherToolQuotas?() }
    }

    @objc private func refreshOtherToolQuotas() { onRefreshOtherToolQuotas?() }

    func refreshPresentationClock() {
        guard isViewLoaded else { return }
        renderedSnapshot = nil
        update(snapshot)
    }

    private func updateQuotaDetails(_ details: [StatusDetailsQuotaDetail],
                                    in stack: NSStackView,
                                    identifierPrefix: String) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, detail) in details.enumerated() {
            let title = NSTextField(wrappingLabelWithString: detail.title)
            title.font = .systemFont(ofSize: 11, weight: .medium)
            title.textColor = .labelColor
            title.maximumNumberOfLines = 1
            title.lineBreakMode = .byTruncatingTail
            title.identifier = NSUserInterfaceItemIdentifier("\(identifierPrefix).\(index).title")

            let value = NSTextField(wrappingLabelWithString: detail.value)
            value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            value.textColor = .labelColor
            value.maximumNumberOfLines = 2
            value.lineBreakMode = .byWordWrapping
            value.preferredMaxLayoutWidth = StatusDetailsLayout.cardInnerWidth
            value.identifier = NSUserInterfaceItemIdentifier("\(identifierPrefix).\(index).value")

            let row = NSStackView()
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 1
            row.addArrangedSubview(title)
            row.addArrangedSubview(value)
            if let status = detail.status, !status.isEmpty {
                let statusLabel = NSTextField(wrappingLabelWithString: status)
                statusLabel.font = .systemFont(ofSize: 10)
                statusLabel.textColor = .labelColor
                statusLabel.maximumNumberOfLines = 1
                statusLabel.lineBreakMode = .byTruncatingTail
                statusLabel.identifier = NSUserInterfaceItemIdentifier("\(identifierPrefix).\(index).status")
                row.addArrangedSubview(statusLabel)
            }
            row.setAccessibilityElement(true)
            row.setAccessibilityLabel([detail.title, detail.value, detail.status]
                .compactMap { $0 }.joined(separator: "，"))
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    func preferredContentHeight(maxHeight: CGFloat) -> CGFloat {
        _ = view
        contentStack.layoutSubtreeIfNeeded()
        footerStack.layoutSubtreeIfNeeded()
        let naturalHeight = contentStack.fittingSize.height
            + StatusDetailsLayout.scrollToFooterGap
            + StatusDetailsLayout.footerHeight
            + StatusDetailsLayout.footerBottomInset
        return min(max(360, naturalHeight), maxHeight)
    }

    func scrollToTop() {
        guard isViewLoaded else { return }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    var hasVerticalScroller: Bool { scrollView.hasVerticalScroller }

    @objc private func clipViewFrameChanged() { updateDocumentFrame() }
    @objc private func showMore() { onMore?() }
    @objc private func openPerformanceDetails() { onPerformanceDetails?() }
    @objc private func openDisplaySettings() { onDisplaySettings?() }
    @objc private func refreshData() { onRefresh?() }

    @objc private func copyExactToken() {
        guard let text = StatusDetailsPresentation.tokenCopyText(from: snapshot.tokenExactText) else { return }
        if let onCopyToken {
            onCopyToken(text)
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        tokenCopyFeedbackGeneration += 1
        let generation = tokenCopyFeedbackGeneration
        let copiedSnapshot = snapshot
        tokenCopyFeedback.stringValue = "已复制"
        tokenCopyFeedback.isHidden = false
        updateDocumentFrame()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.snapshot == copiedSnapshot,
                  self.tokenCopyFeedbackGeneration == generation else { return }
            self.tokenCopyFeedback.stringValue = ""
            self.tokenCopyFeedback.isHidden = true
            self.updateDocumentFrame()
        }
    }

    private func sectionHeading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .labelColor
        label.identifier = NSUserInterfaceItemIdentifier("details.sectionHeading")
        return label
    }

    private func flexibleSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return spacer
    }

    private func addBodyRow(_ row: NSView, spacingAfter: CGFloat? = nil) {
        contentStack.addArrangedSubview(row)
        row.widthAnchor.constraint(
            equalTo: contentStack.widthAnchor,
            constant: -StatusDetailsLayout.horizontalMargin * 2
        ).isActive = true
        if let spacingAfter { contentStack.setCustomSpacing(spacingAfter, after: row) }
    }

    private func updateDocumentFrame() {
        let clipWidth = scrollView.contentView.bounds.width
        let width = clipWidth > 100 ? clipWidth : StatusDetailsLayout.panelWidth
        if documentWidthConstraint?.constant != width { documentWidthConstraint?.constant = width }
        contentStack.layoutSubtreeIfNeeded()
        let height = max(1, contentStack.fittingSize.height)
        contentStack.setFrameSize(NSSize(width: width, height: height))
        contentStack.layoutSubtreeIfNeeded()
    }
}

@MainActor
private final class StatusDetailsDocumentStackView: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
class StatusDetailsCardView: NSView {
    init(content: NSView? = nil, horizontalPadding: CGFloat = StatusDetailsLayout.cardHorizontalPadding, verticalPadding: CGFloat = StatusDetailsLayout.cardVerticalPadding) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("details.card")
        if let content { pin(content, horizontalPadding: horizontalPadding, verticalPadding: verticalPadding) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func pin(
        _ content: NSView,
        horizontalPadding: CGFloat = StatusDetailsLayout.cardHorizontalPadding,
        verticalPadding: CGFloat = StatusDetailsLayout.cardVerticalPadding
    ) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
            content.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: StatusDetailsLayout.cardCornerRadius,
            yRadius: StatusDetailsLayout.cardCornerRadius
        )
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

@MainActor
private final class StatusDetailsQuotaCard: StatusDetailsCardView {
    private let titleLabel: NSTextField
    private let percentLabel = NSTextField(labelWithString: "--")
    private let warningIcon = NSImageView(image: NSImage(
        systemSymbolName: "exclamationmark.triangle.fill",
        accessibilityDescription: "额度偏低"
    ) ?? NSImage())
    private let secondaryLabel = NSTextField(labelWithString: "暂无数据")
    private let progress = StatusDetailsQuotaProgressView()
    private let resetLabel = NSTextField(wrappingLabelWithString: "重置时间未知")

    init(title: String) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(content: nil)
        titleLabel.textColor = .labelColor
        percentLabel.identifier = NSUserInterfaceItemIdentifier("quota.value.\(title)")
        warningIcon.identifier = NSUserInterfaceItemIdentifier("quota.warning.\(title)")
        secondaryLabel.identifier = NSUserInterfaceItemIdentifier("quota.secondary.\(title)")
        resetLabel.identifier = NSUserInterfaceItemIdentifier("quota.reset.\(title)")
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        percentLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        warningIcon.contentTintColor = .systemOrange
        warningIcon.setAccessibilityElement(false)
        warningIcon.widthAnchor.constraint(equalToConstant: 13).isActive = true
        warningIcon.heightAnchor.constraint(equalToConstant: 13).isActive = true
        let valueRow = NSStackView(views: [warningIcon, percentLabel])
        valueRow.orientation = .horizontal
        valueRow.alignment = .centerY
        valueRow.spacing = 5
        valueRow.heightAnchor.constraint(equalToConstant: 26).isActive = true
        secondaryLabel.font = .systemFont(ofSize: 11)
        secondaryLabel.textColor = .labelColor
        secondaryLabel.alignment = .right
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let titleRow = NSStackView(views: [titleLabel, spacer, secondaryLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .lastBaseline
        titleRow.spacing = 6
        resetLabel.font = .systemFont(ofSize: 11)
        resetLabel.textColor = .labelColor
        resetLabel.maximumNumberOfLines = 2
        resetLabel.preferredMaxLayoutWidth = StatusDetailsLayout.quotaCardInnerWidth
        resetLabel.lineBreakMode = .byWordWrapping
        resetLabel.cell?.truncatesLastVisibleLine = true
        let stack = NSStackView(views: [titleRow, valueRow, progress, resetLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(8, after: valueRow)
        stack.setCustomSpacing(6, after: progress)
        pin(stack)
        NSLayoutConstraint.activate([
            titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            valueRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resetLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String, percent: Int?, resetText: String, stale: Bool,
                sourceLabel: String?, sourceUpdatedText: String?, awaitingReset: Bool) {
        titleLabel.stringValue = title
        let value = StatusDetailsPresentation.quotaPercent(percent)
        percentLabel.stringValue = StatusDetailsPresentation.quotaPrimaryText(value, stale: stale)
        let secondary = StatusDetailsPresentation.quotaSecondaryText(
            value, stale: stale, awaitingReset: awaitingReset
        )
        secondaryLabel.stringValue = [sourceLabel, sourceUpdatedText, secondary.isEmpty ? nil : secondary]
            .compactMap { $0 }.joined(separator: " · ")
        secondaryLabel.isHidden = secondaryLabel.stringValue.isEmpty
        progress.value = value.map(Double.init)
        let statusColor: NSColor
        let isLow = value.map { $0 < 50 } ?? false
        if stale || value == nil {
            statusColor = .secondaryLabelColor
        } else if let value, value < 20 {
            statusColor = .systemRed
        } else if let value, value < 50 {
            statusColor = .systemOrange
        } else {
            statusColor = .labelColor
        }
        warningIcon.isHidden = stale || !isLow
        warningIcon.contentTintColor = value.map { $0 < 20 ? .systemRed : .systemOrange }
        warningIcon.toolTip = warningIcon.isHidden ? nil : "额度偏低"
        progress.fillColor = stale || value == nil ? .tertiaryLabelColor : statusColor
        percentLabel.textColor = .labelColor
        secondaryLabel.textColor = .labelColor
        resetLabel.stringValue = StatusDetailsPresentation.quotaResetDisplayText(resetText)
        resetLabel.toolTip = resetLabel.stringValue
        setAccessibilityElement(true)
        let lowText = warningIcon.isHidden ? "" : "，额度偏低"
        let sourceText = sourceLabel.map { "，\($0)" } ?? ""
        setAccessibilityLabel("\(title)，\(StatusDetailsPresentation.quotaText(value, stale: stale, awaitingReset: awaitingReset))\(lowText)\(sourceText)，\(resetLabel.stringValue)")
    }
}

@MainActor
private final class StatusDetailsQuotaProgressView: NSView {
    var value: Double? { didSet { needsDisplay = true } }
    var fillColor: NSColor = .labelColor { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: 120, height: 5) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let track = bounds.insetBy(dx: 0, dy: 0.5)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        guard let value, value > 0 else { return }
        var fill = track
        fill.size.width *= min(100, max(0, value)) / 100
        fillColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: track.height / 2, yRadius: track.height / 2).fill()
    }
}

@MainActor
private final class StatusDetailsQuotaForecastCard: StatusDetailsCardView {
    private static let fieldTitles = [
        "5h 窗口消耗速度",
        "7d 窗口消耗速度",
        "预计 5h 重置时剩余百分比",
        "建议",
    ]

    private let rowsStack: NSStackView
    private let rowStacks: [NSStackView]
    private let titleLabels: [NSTextField]
    private let valueLabels: [NSTextField]
    private let sourceNote: NSTextField

    init() {
        let titles = Self.fieldTitles.map { NSTextField(labelWithString: $0) }
        let values = Self.fieldTitles.map { _ in NSTextField(wrappingLabelWithString: "") }
        let rows = zip(titles, values).map { title, value in
            let row = NSStackView(views: [title, value])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 3
            return row
        }
        let rowsStack = NSStackView(views: rows)
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        let sourceNote = NSTextField(labelWithString: "本机记录趋势；账号归属未确认，不代表当前 CLI 额度")
        let stack = NSStackView(views: [sourceNote, rowsStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7

        self.rowsStack = rowsStack
        rowStacks = rows
        titleLabels = titles
        valueLabels = values
        self.sourceNote = sourceNote
        super.init(content: nil)

        identifier = NSUserInterfaceItemIdentifier("details.quotaForecast.card")
        rowsStack.identifier = NSUserInterfaceItemIdentifier("details.quotaForecast.rows")
        sourceNote.identifier = NSUserInterfaceItemIdentifier("details.quotaForecast.sourceNote")
        sourceNote.font = .systemFont(ofSize: 10)
        sourceNote.textColor = .labelColor
        for (index, (title, value)) in zip(titleLabels, valueLabels).enumerated() {
            title.font = .systemFont(ofSize: 11, weight: .medium)
            title.textColor = .labelColor
            title.identifier = NSUserInterfaceItemIdentifier("details.quotaForecast.\(index).title")

            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            value.textColor = .labelColor
            value.lineBreakMode = .byWordWrapping
            value.maximumNumberOfLines = 2
            value.preferredMaxLayoutWidth = StatusDetailsLayout.cardInnerWidth
            value.identifier = NSUserInterfaceItemIdentifier("details.quotaForecast.\(index).value")
            value.toolTip = nil

            let row = rowStacks[index]
            row.setAccessibilityElement(true)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            title.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
            value.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
        pin(stack, verticalPadding: 9)
        stack.widthAnchor.constraint(equalTo: widthAnchor, constant: -StatusDetailsLayout.cardHorizontalPadding * 2).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ summary: QuotaForecastSummary?) {
        let rows = StatusDetailsPresentation.quotaForecastRows(summary)
        for index in rows.indices {
            let row = rows[index]
            titleLabels[index].stringValue = row.title
            valueLabels[index].stringValue = row.value
            valueLabels[index].toolTip = row.value
            rowStacks[index].setAccessibilityLabel("\(row.title)，\(row.value)")
        }
    }
}

private final class CodexProbeProgressRelay: @unchecked Sendable {
    private let handler: @MainActor @Sendable (CodexProbeProgress) -> Void

    init(handler: @escaping @MainActor @Sendable (CodexProbeProgress) -> Void) {
        self.handler = handler
    }

    func send(_ progress: CodexProbeProgress) {
        let handler = handler
        Task { @MainActor in handler(progress) }
    }
}

@MainActor
final class StatusDetailsSpeedCard: StatusDetailsCardView {
    private let icon = NSImageView(image: NSImage(
        systemSymbolName: "speedometer",
        accessibilityDescription: "AI 速度"
    ) ?? NSImage())
    private let titleLabel = NSTextField(labelWithString: "AI 速度")
    private let measureButton = NSButton(title: "测速", target: nil, action: nil)
    let intelligenceButton = NSButton(title: "测智", target: nil, action: nil)
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    let intelligenceResultLabel = NSTextField(labelWithString: "")
    let intelligenceCancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let intelligenceStatusRow = NSStackView()
    private let rowsStack = NSStackView()
    private let footnoteLabel = NSTextField(labelWithString: "")
    var onMeasure: (() -> Void)?
    var detectIntelligence: (@escaping CodexProbeProgressHandler) async -> CodexModelSwitchResult = { progress in
        await CodexActiveModelProbe().run(onProgress: progress)
    }
    private var intelligenceTask: Task<Void, Never>?
    private var intelligenceGate = CodexModelSwitchRunGate()
    private var intelligenceRunID = 0

    init() {
        super.init(content: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.identifier = NSUserInterfaceItemIdentifier("speed.title")
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        measureButton.identifier = NSUserInterfaceItemIdentifier("speed.measure")
        measureButton.image = NSImage(systemSymbolName: "speedometer", accessibilityDescription: "测速")
        measureButton.imagePosition = .imageLeading
        measureButton.imageHugsTitle = true
        measureButton.bezelStyle = .rounded
        measureButton.controlSize = .regular
        measureButton.focusRingType = .default
        measureButton.target = self
        measureButton.action = #selector(measure)
        measureButton.widthAnchor.constraint(equalToConstant: 96).isActive = true
        measureButton.setContentHuggingPriority(.required, for: .horizontal)

        intelligenceButton.identifier = NSUserInterfaceItemIdentifier("speed.intelligence")
        intelligenceButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "测智")
        intelligenceButton.imagePosition = .imageLeading
        intelligenceButton.bezelStyle = .rounded
        intelligenceButton.controlSize = .regular
        intelligenceButton.target = self
        intelligenceButton.action = #selector(checkIntelligence)
        intelligenceButton.widthAnchor.constraint(equalToConstant: 76).isActive = true
        intelligenceButton.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let heading = NSStackView(views: [icon, titleLabel, spacer, measureButton, intelligenceButton])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 6

        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .labelColor
        detailLabel.maximumNumberOfLines = 2
        detailLabel.preferredMaxLayoutWidth = StatusDetailsLayout.cardInnerWidth
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.cell?.truncatesLastVisibleLine = true
        detailLabel.identifier = NSUserInterfaceItemIdentifier("speed.detail")

        intelligenceResultLabel.font = .systemFont(ofSize: 11)
        intelligenceResultLabel.textColor = .labelColor
        intelligenceResultLabel.identifier = NSUserInterfaceItemIdentifier("speed.intelligence.result")
        intelligenceResultLabel.isHidden = true
        intelligenceResultLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        intelligenceCancelButton.identifier = NSUserInterfaceItemIdentifier("speed.intelligence.cancel")
        intelligenceCancelButton.bezelStyle = .rounded
        intelligenceCancelButton.controlSize = .small
        intelligenceCancelButton.target = self
        intelligenceCancelButton.action = #selector(cancelIntelligence)
        intelligenceCancelButton.isHidden = true
        intelligenceCancelButton.setContentHuggingPriority(.required, for: .horizontal)
        let statusSpacer = NSView()
        statusSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        statusSpacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        intelligenceStatusRow.orientation = .horizontal
        intelligenceStatusRow.alignment = .centerY
        intelligenceStatusRow.spacing = 6
        intelligenceStatusRow.addArrangedSubview(intelligenceResultLabel)
        intelligenceStatusRow.addArrangedSubview(statusSpacer)
        intelligenceStatusRow.addArrangedSubview(intelligenceCancelButton)
        intelligenceStatusRow.isHidden = true

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 4
        rowsStack.identifier = NSUserInterfaceItemIdentifier("speed.rows")

        footnoteLabel.font = .systemFont(ofSize: 11)
        footnoteLabel.textColor = .labelColor
        footnoteLabel.identifier = NSUserInterfaceItemIdentifier("speed.footnote")

        let stack = NSStackView(views: [heading, detailLabel, intelligenceStatusRow, rowsStack, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        pin(stack, verticalPadding: 9)
        NSLayoutConstraint.activate([
            heading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            intelligenceStatusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func measure() { onMeasure?() }

    @objc func checkIntelligence() {
        guard intelligenceGate.begin() else { return }
        intelligenceRunID += 1
        let runID = intelligenceRunID
        intelligenceButton.isEnabled = false
        intelligenceButton.title = "测智中…"
        intelligenceResultLabel.stringValue = CodexProbeProgress.preflight.message
        intelligenceResultLabel.isHidden = false
        intelligenceStatusRow.isHidden = false
        intelligenceCancelButton.title = "取消"
        intelligenceCancelButton.isEnabled = true
        intelligenceCancelButton.isHidden = false
        let relay = CodexProbeProgressRelay { [weak self] progress in
            guard let self, self.intelligenceRunID == runID, self.intelligenceTask != nil else { return }
            self.intelligenceResultLabel.stringValue = progress.message
        }
        intelligenceTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.detectIntelligence { progress in relay.send(progress) }
            self.completeIntelligence(result)
        }
    }

    @objc func cancelIntelligence() {
        guard intelligenceTask != nil else { return }
        intelligenceCancelButton.isEnabled = false
        intelligenceCancelButton.title = "取消中…"
        intelligenceResultLabel.stringValue = "正在取消…"
        intelligenceTask?.cancel()
    }

    private func completeIntelligence(_ result: CodexModelSwitchResult) {
        intelligenceTask = nil
        intelligenceButton.title = "测智"
        intelligenceButton.isEnabled = true
        intelligenceResultLabel.stringValue = result.displayMessage
        intelligenceResultLabel.isHidden = false
        intelligenceStatusRow.isHidden = false
        intelligenceCancelButton.isHidden = true
        intelligenceCancelButton.isEnabled = true
        intelligenceCancelButton.title = "取消"
        intelligenceGate.finish()
    }

    func update(_ speed: StatusDetailsSpeed) {
        titleLabel.stringValue = "AI 速度"
        measureButton.title = speed.isMeasuring ? "测速中…" : "测速"
        measureButton.isEnabled = !speed.isMeasuring
        let helpText = speed.isMeasuring ? "正在读取最近的 AI 输出记录" : "读取最近一次 AI 输出速度，不会常驻监测"
        measureButton.toolTip = helpText
        measureButton.setAccessibilityLabel(speed.isMeasuring ? "测速中" : "测速")
        measureButton.setAccessibilityHelp(helpText)
        intelligenceButton.toolTip = "使用现有 Codex 登录和当前 Codex 路由发起最多三次短请求，检查主、备用与主模型是否可完成；不发送工作区内容"

        let detail: String?
        if speed.hasResult && speed.rows.isEmpty {
            detail = "未找到可用速度，请检查近期会话记录是否可读"
        } else {
            detail = nil
        }
        detailLabel.stringValue = detail ?? ""
        detailLabel.isHidden = detail == nil
        detailLabel.toolTip = detail

        for view in rowsStack.arrangedSubviews { rowsStack.removeArrangedSubview(view); view.removeFromSuperview() }
        for row in speed.rows {
            let name = NSTextField(labelWithString: row.name)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.textColor = .labelColor
            name.lineBreakMode = .byTruncatingTail
            name.identifier = NSUserInterfaceItemIdentifier("speed.row.name")
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let value = NSTextField(labelWithString: row.value)
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            value.textColor = .labelColor
            value.alignment = .right
            value.identifier = NSUserInterfaceItemIdentifier("speed.row.value")
            value.setContentCompressionResistancePriority(.required, for: .horizontal)
            value.setContentHuggingPriority(.required, for: .horizontal)
            let spacer = NSView()
            spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            let line = NSStackView(views: [name, spacer, value])
            line.orientation = .horizontal
            line.alignment = .centerY
            line.spacing = 6
            line.toolTip = row.detail.isEmpty ? nil : row.detail
            line.setAccessibilityElement(true)
            line.setAccessibilityLabel("\(row.name)，\(row.value)")
            rowsStack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
        rowsStack.isHidden = speed.rows.isEmpty

        footnoteLabel.stringValue = speed.measuredAtText ?? ""
        footnoteLabel.isHidden = speed.measuredAtText == nil
    }
}

@MainActor
private final class StatusDetailsBadgeBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

@MainActor
private final class StatusDetailsPopoverRootView: NSVisualEffectView {
    private let opaquePreviewBackground: Bool
    var onLayout: (() -> Void)?

    init(opaquePreviewBackground: Bool = false) {
        self.opaquePreviewBackground = opaquePreviewBackground
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        guard opaquePreviewBackground else {
            super.draw(dirtyRect)
            return
        }
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}
