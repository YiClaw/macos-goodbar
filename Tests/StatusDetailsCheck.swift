import AppKit

@MainActor
private final class LifecyclePopoverFixture: NSPopover {
    private var fixtureIsShown = false

    override var isShown: Bool { fixtureIsShown }

    override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
        guard !fixtureIsShown else { return }
        fixtureIsShown = true
        if let controller = delegate as? StatusDetailsPopoverController {
            controller.popoverDidShow(Notification(name: Notification.Name("LifecyclePopoverFixture.didShow"), object: self))
        }
    }

    override func performClose(_ sender: Any?) {
        guard fixtureIsShown else { return }
        fixtureIsShown = false
        if let controller = delegate as? StatusDetailsPopoverController {
            controller.popoverDidClose(Notification(name: Notification.Name("LifecyclePopoverFixture.didClose"), object: self))
        }
    }
}

@MainActor
private final class MenuActionFixture: NSObject {
    @objc func openQuota(_ sender: NSMenuItem) {}
}

@main
@MainActor
struct StatusDetailsCheck {
    private static var failures = 0

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        check(StatusDetailsPresentation.quotaPercent(68) == 68, "quota progress follows remaining percentage")
        check(StatusDetailsPresentation.quotaPercent(140) == 100, "quota percentage is clamped")
        check(StatusDetailsPresentation.quotaText(nil, stale: true) == "暂无数据", "missing quota is not shown as zero or stale data")
        check(StatusDetailsPresentation.quotaText(24, stale: true).contains("已过期"), "stale quota is explicitly marked")
        check(StatusDetailsPresentation.quotaText(nil, stale: false, awaitingReset: true) == "额度待更新", "expired windows are waiting for new quota data")
        check(StatusDetailsPresentation.quotaText(68, stale: false).contains("剩余 68%"), "quota card identifies its value as remaining")
        check(StatusDetailsPresentation.quotaPrimaryText(68, stale: false) == "剩余 68%", "fresh quota uses a large remaining value")
        check(StatusDetailsPresentation.quotaPrimaryText(21, stale: true) == "21%", "stale quota value stays concise")
        check(StatusDetailsPresentation.quotaSecondaryText(21, stale: true, awaitingReset: false) == "历史额度，已过期", "stale quota has a historical label")
        check(StatusDetailsPresentation.quotaSecondaryText(nil, stale: false, awaitingReset: true) == "额度待更新", "missing reset data has a neutral label")
        check(StatusDetailsPresentation.quotaResetDisplayText("重置于 4 天后") == "4 天后重置", "known quota reset is stated as time until reset")
        check(StatusDetailsPresentation.quotaResetDisplayText("3天2时") == "3天2时后重置", "countdown-only quota reset gets an explicit suffix")
        check(StatusDetailsPresentation.quotaResetDisplayText("重置时间未知") == "重置时间未知", "unknown quota reset stays explicit without inventing a time")
        verifyQuotaMenuEntry()
        check(StatusDetailsPresentation.shortTokenText(123_456) == "12万", "short token value is readable")
        check(StatusDetailsPresentation.exactTokenText(123_456).filter(\.isNumber) == "123456", "full token value is available")
        check(StatusDetailsPresentation.tokenCopyText(from: "完整值 98,765,432") == "98765432", "copy action uses the full ungrouped decimal count")
        check(StatusDetailsPresentation.tokenCopyText(from: "暂无数据") == nil, "missing token data is not copyable")
        check(StatusDetailsPresentation.tokenFreshnessText(updatedText: "更新于刚刚", stale: false, hasValue: true) == nil, "fresh token timestamp is omitted")
        check(StatusDetailsPresentation.tokenFreshnessText(updatedText: "更新于 8 天前", stale: true, hasValue: true) == "数据已过期 · 更新于 8 天前", "stale token freshness remains meaningful")
        check(StatusDetailsPresentation.tokenFreshnessText(updatedText: "更新时间未知", stale: false, hasValue: true) == "更新时间未知", "unknown token freshness remains visible")
        let quotaTime = Date(timeIntervalSince1970: 1_800_000_000)
        verifyCodexQuotaWindowMerging(now: quotaTime)
        let mergedQuotaWindows = StatusDetailsPresentation.replacingQuotaWindow(
            .init(title: "5 小时", remainingPercent: 44, resetText: "1时0分后重置", sourceLabel: "服务端"),
            in: [
                .init(title: "5 小时", remainingPercent: 62, resetText: "1时0分后重置", sourceLabel: "本机记录"),
                .init(title: "7 天", remainingPercent: 73, resetText: "4天0时后重置", sourceLabel: "本机记录"),
            ]
        )
        check(mergedQuotaWindows.count == 2 && mergedQuotaWindows.filter { $0.title == "5 小时" }.count == 1
              && mergedQuotaWindows.first(where: { $0.title == "5 小时" })?.sourceLabel == "服务端"
              && mergedQuotaWindows.first(where: { $0.title == "7 天" })?.sourceLabel == "本机记录",
              "a window replacement keeps one result per supported title")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let labelContrast = contrastRatio(.labelColor, against: .windowBackgroundColor, appearance: appearance)
            let secondaryContrast = contrastRatio(.secondaryLabelColor, against: .windowBackgroundColor, appearance: appearance)
            check(labelContrast >= 4.5, "\(appearance.rawValue) primary text contrast is \(String(format: "%.2f", labelContrast)):1")
            print("INFO: \(appearance.rawValue) secondaryLabelColor contrast is \(String(format: "%.2f", secondaryContrast)):1; detail copy uses labelColor")
        }
        check(StatusDetailsPopoverController.isEscapeKeyCode(53), "Escape key is recognized")
        check(!StatusDetailsPopoverController.isEscapeKeyCode(36), "other keys do not dismiss the popover")
        verifyOutsideDismissal()

        let light = healthyFixture()
        let dark = longUnknownFixture()
        let low = lowQuotaFixture()
        let maxToken = maximumTokenFixture()
        verifyViewAndActions(light, appearance: .aqua)
        verifyViewAndActions(dark, appearance: .darkAqua)
        verifyViewAndActions(low, appearance: .darkAqua)
        verifyViewAndActions(maxToken, appearance: .darkAqua)
        verifyViewAndActions(noDataFixture(), appearance: .aqua)
        verifyViewAndActions(missingFiveHourFixture(), appearance: .aqua)
        verifyViewAndActions(awaitingResetFixture(), appearance: .darkAqua)
        verifyViewAndActions(localQuotaFixture(), appearance: .aqua)
        verifyConditionalMetricsVisibility()
        verifyViewAndActions(speedFixture(measuredFixture), appearance: .aqua)
        verifyViewAndActions(speedFixture(measuredFixture), appearance: .darkAqua)
        verifyViewAndActions(speedFixture(emptyMeasuredFixture), appearance: .aqua)
        verifyViewAndActions(speedFixture(measuringFixture), appearance: .darkAqua)
        verifyViewAndActions(speedFixture(measuringWithResultFixture), appearance: .aqua)
        verifyViewAndActions(popoverQuotaFixture(), appearance: .aqua)
        verifyViewAndActions(popoverQuotaFixture(), appearance: .darkAqua)
        verifyPopoverQuotaScrollAndInitialVisibility()
        verifyOtherToolQuotaDisclosure()
        verifyMagpieAccountPopover()
        verifySpeedPresentation()
        verifyIntelligenceButtonState()
        if ProcessInfo.processInfo.environment["STATUS_DETAILS_CAPTURE_PREVIEWS"] == "1" {
            render(light, appearance: .aqua, name: "status-details-light-healthy.png")
            render(dark, appearance: .darkAqua, name: "status-details-dark-long-unknown.png")
            render(low, appearance: .darkAqua, name: "status-details-dark-low-quota.png")
            render(maxToken, appearance: .darkAqua, name: "status-details-dark-maximum-token.png")
            render(noDataFixture(), appearance: .aqua, name: "status-details-light-no-data.png")
            render(missingFiveHourFixture(), appearance: .aqua, name: "status-details-light-missing-five-hour.png")
            render(awaitingResetFixture(), appearance: .darkAqua, name: "status-details-dark-awaiting-reset.png")
            render(popoverQuotaFixture(), appearance: .aqua, name: "status-details-light-ai-quota.png")
            render(popoverQuotaFixture(), appearance: .darkAqua, name: "status-details-dark-ai-quota.png")
            render(light, appearance: .aqua, name: "status-details-light-speed-unmeasured.png")
            render(speedFixture(.unmeasured), appearance: .darkAqua, name: "status-details-dark-speed-unmeasured.png")
            render(speedFixture(measuredFixture), appearance: .aqua, name: "status-details-light-speed-measured.png")
            render(speedFixture(measuredFixture), appearance: .darkAqua, name: "status-details-dark-speed-measured.png")
            render(speedFixture(emptyMeasuredFixture), appearance: .aqua, name: "status-details-light-speed-empty.png")
            render(speedFixture(measuringFixture), appearance: .darkAqua, name: "status-details-dark-speed-measuring.png")
        } else {
            print("SKIP: AppKit hierarchy PNG previews require STATUS_DETAILS_CAPTURE_PREVIEWS=1")
        }

        if failures > 0 {
            fputs("FAIL: \(failures) status details checks failed\n", stderr)
            exit(1)
        }
        print("PASS: quota freshness/progress, token display, on-demand speed, Escape, and accessibility routes")
    }

    private static func verifyQuotaMenuEntry() {
        let target = MenuActionFixture()
        let action = #selector(MenuActionFixture.openQuota(_:))
        let rightClickMenu = NSMenu(title: "Synthetic status menu")
        let appMenu = NSMenu(title: "Synthetic app menu")
        let rightClickItem = AIToolsMenu.addQuotaItem(to: rightClickMenu, target: target, action: action)
        let appItem = AIToolsMenu.addQuotaItem(to: appMenu, target: target, action: action)

        for (menu, item) in [(rightClickMenu, rightClickItem), (appMenu, appItem)] {
            check(menu.items.count == 1 && menu.items.first === item && item.title == "额度…",
                  "both synthetic menus expose the same direct first-level quota entry")
            check(item.submenu == nil && item.representedObject as? String == AIToolsMenu.quotaRepresentedObject,
                  "the quota action has no AI Tools submenu and routes to the shared quota page")
            check(item.target === target && item.action == action,
                  "both menu entries route through the production quota-window action")
        }
    }

    private static func verifyCodexQuotaWindowMerging(now: Date) {
        let fiveHourReset = now.addingTimeInterval(3_600)
        let sevenDayReset = now.addingTimeInterval(86_400)
        let server = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "primary", remainingPercent: 0, resetsAt: fiveHourReset,
                              windowDurationMinutes: 300),
            AIToolQuotaWindow(label: "secondary", remainingPercent: 20, resetsAt: sevenDayReset,
                              windowDurationMinutes: 10_080),
        ], collectedAt: now, isLocalRecord: false, accountID: "account-a")
        let local = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "legacy primary", remainingPercent: 48, resetsAt: fiveHourReset,
                              windowDurationMinutes: 300, observedAt: now.addingTimeInterval(-60)),
            AIToolQuotaWindow(label: "legacy secondary", remainingPercent: 73, resetsAt: sevenDayReset,
                              windowDurationMinutes: 10_080, observedAt: now.addingTimeInterval(-120)),
        ], collectedAt: now.addingTimeInterval(-120), isLocalRecord: true)
        let matched = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: server, serverScopeConfirmed: true, now: now
        )
        check(matched.first(where: { $0.title == "5 小时" })?.remainingPercent == 0
              && matched.first(where: { $0.title == "5 小时" })?.sourceLabel == "服务端",
              "a true server zero wins by its 300-minute duration and is not treated as missing")
        check(matched.first(where: { $0.title == "7 天" })?.remainingPercent == 20,
              "the seven-day window follows 10080 minutes even when server order/labels differ")
        let syntheticMenuBarDurations: Set<Int> = [300]
        check(!syntheticMenuBarDurations.contains(10_080)
              && matched.first(where: { $0.title == "7 天" })?.remainingPercent == 20,
              "a menu-bar layout without the seven-day item does not filter the popover's seven-day card")

        let partialServer = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "anything", remainingPercent: 35, resetsAt: fiveHourReset,
                              windowDurationMinutes: 300),
        ], collectedAt: now, isLocalRecord: false, accountID: "account-a")
        let partial = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: partialServer, serverScopeConfirmed: true, now: now
        )
        check(partial.first(where: { $0.title == "5 小时" })?.remainingPercent == 35
              && partial.first(where: { $0.title == "7 天" })?.remainingPercent == nil
              && partial.first(where: { $0.title == "7 天" })?.resetText == "服务未提供此窗口"
              && partial.first(where: { $0.title == "7 天" })?.sourceLabel == "服务端",
              "a partial server reading leaves its missing window explicitly unavailable")
        let confirmedLocal = AIToolQuotaReading(windows: local.windows, collectedAt: local.collectedAt,
                                                isLocalRecord: true, accountID: "account-a")
        let sameAccountMerge = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: partialServer, serverScopeConfirmed: true,
            localReading: confirmedLocal, localIsStale: false, now: now
        )
        check(sameAccountMerge.first(where: { $0.title == "5 小时" })?.remainingPercent == 35
              && sameAccountMerge.first(where: { $0.title == "5 小时" })?.sourceLabel == "服务端"
              && sameAccountMerge.first(where: { $0.title == "7 天" })?.remainingPercent == 73
              && sameAccountMerge.first(where: { $0.title == "7 天" })?.sourceLabel == "本机记录",
              "a per-window local fallback is allowed only for an explicitly matching account ID")
        let independentLocal = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: local, isStale: false, awaitingReset: false, now: now
        )
        check(independentLocal.first(where: { $0.title == "5 小时" })?.remainingPercent == 48
              && independentLocal.first(where: { $0.title == "5 小时" })?.sourceLabel == "本机记录"
              && independentLocal.first(where: { $0.title == "5 小时" })?.sourceUpdatedText?.contains("更新于") == true
              && independentLocal.first(where: { $0.title == "7 天" })?.remainingPercent == 73
              && independentLocal.first(where: { $0.title == "7 天" })?.sourceUpdatedText != independentLocal.first(where: { $0.title == "5 小时" })?.sourceUpdatedText,
              "an ownerless local snapshot keeps both windows, their independent source and per-window update times")
        check(StatusDetailsPresentation.localCodexQuotaDetails(independentLocal).count == 2,
              "the local two-window structure can be rendered independently beside server cards")

        let noIdentityLocal = AIToolQuotaReading(windows: local.windows, collectedAt: local.collectedAt,
                                                 isLocalRecord: true)
        let unknownLocal = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: noIdentityLocal, isStale: false, awaitingReset: false, now: now
        )
        let otherAccountLocal = AIToolQuotaReading(windows: local.windows, collectedAt: local.collectedAt,
                                                   isLocalRecord: true, accountID: "account-b")
        let crossAccountLocal = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: otherAccountLocal, isStale: false, awaitingReset: false, now: now
        )
        check(unknownLocal.first(where: { $0.title == "7 天" })?.remainingPercent == 73
              && crossAccountLocal.first(where: { $0.title == "7 天" })?.remainingPercent == 73
              && partial.first(where: { $0.title == "7 天" })?.remainingPercent == nil
              && StatusDetailsPresentation.codexQuotaWindows(
                serverReading: partialServer, serverScopeConfirmed: true,
                localReading: noIdentityLocal, localIsStale: false, now: now
              ).first(where: { $0.title == "7 天" })?.remainingPercent == nil,
              "known or unknown local scope stays in its own structure and never fills the current server window")

        let unconfirmed = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: server, serverScopeConfirmed: false, now: now
        )
        check(unconfirmed.allSatisfy { $0.remainingPercent == nil },
              "a previous server reading is hidden when the current CLI scope is unconfirmed")
        let localFallback = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: local, isStale: false, awaitingReset: false, now: now
        )
        check(localFallback.map(\.sourceLabel) == ["本机记录", "本机记录"]
              && localFallback.map(\.remainingPercent) == [48, 73],
              "when the server scope is unconfirmed the original two cards can show explicitly local values")

        let misleadingLabels = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "5小时", remainingPercent: 1, resetsAt: fiveHourReset),
        ], collectedAt: now, isLocalRecord: false, accountID: "account-a")
        let unidentified = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: misleadingLabels, serverScopeConfirmed: true, now: now
        )
        check(unidentified.allSatisfy { $0.remainingPercent == nil && $0.resetText == "服务未提供此窗口" },
              "a display label cannot substitute for a missing authoritative duration")

        let expiredServer = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "primary", remainingPercent: 0, resetsAt: now.addingTimeInterval(-1),
                              windowDurationMinutes: 300),
        ], collectedAt: now, isLocalRecord: false, accountID: "account-a")
        let expired = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: expiredServer, serverScopeConfirmed: true, now: now
        )
        check(expired.first(where: { $0.title == "5 小时" })?.remainingPercent == nil
              && expired.first(where: { $0.title == "5 小时" })?.awaitingReset == true
              && expired.first(where: { $0.title == "5 小时" })?.resetText.contains("已到") == true,
              "a reset-expired window becomes an explicit awaiting state instead of a current percentage")
        let expiredLocal = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: .init(windows: [
                .init(label: "legacy primary", remainingPercent: 0, resetsAt: now.addingTimeInterval(-1),
                      windowDurationMinutes: 300, observedAt: now.addingTimeInterval(-300)),
            ], collectedAt: now.addingTimeInterval(-300), isLocalRecord: true),
            isStale: false, awaitingReset: false, now: now
        )
        check(expiredLocal.first(where: { $0.title == "5 小时" })?.remainingPercent == nil
              && expiredLocal.first(where: { $0.title == "5 小时" })?.awaitingReset == true
              && expiredLocal.first(where: { $0.title == "5 小时" })?.sourceLabel == "本机记录",
              "a reset-expired local value is marked historical and awaiting rather than shown current")
        let staleLocal = StatusDetailsPresentation.localCodexQuotaWindows(
            reading: .init(windows: [
                .init(label: "legacy primary", remainingPercent: 0, resetsAt: fiveHourReset,
                      windowDurationMinutes: 300, observedAt: now.addingTimeInterval(-13 * 60 * 60)),
            ], collectedAt: now.addingTimeInterval(-13 * 60 * 60), isLocalRecord: true),
            isStale: true, awaitingReset: false, now: now
        )
        check(staleLocal.first(where: { $0.title == "5 小时" })?.remainingPercent == 0
              && staleLocal.first(where: { $0.title == "5 小时" })?.isStale == true,
              "a genuine local zero remains zero while an old reading is visibly stale")
        let emptyReplyHistory = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: server, serverScopeConfirmed: true, serverIssue: .unsupported,
            now: now
        )
        check(emptyReplyHistory.first(where: { $0.title == "5 小时" })?.isStale == true
              && emptyReplyHistory.first(where: { $0.title == "5 小时" })?.sourceLabel == "服务端",
              "same-account history preserved after an empty reply stays visibly historical with its source")
        check(StatusDetailsPresentation.codexReadStatusText(isRefreshing: true, issue: nil) == "正在读取 Codex 额度…"
              && StatusDetailsPresentation.codexReadStatusText(isRefreshing: false, issue: .needsAuthorization)
                == AIToolReadError.needsAuthorization.message
              && StatusDetailsPresentation.codexReadStatusText(isRefreshing: false, issue: .networkUnavailable)
                == "无法连接 Codex 额度服务，请检查网络后刷新",
              "the quota freshness line identifies loading, auth failure and actionable network failure")
        check(StatusDetailsPresentation.codexResetText(fiveHourReset, now: now).contains("重置于")
              && StatusDetailsPresentation.codexResetText(nil, now: now) == "重置时间未知",
              "real reset dates retain the existing countdown format and missing reset stays unknown")
    }

    private static func verifyOutsideDismissal() {
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            check(StatusDetailsPopoverController.shouldCloseForOutsideEvent(type), "outside \(type.rawValue) mouse-down closes the popover")
        }
        for type in [NSEvent.EventType.leftMouseUp, .mouseMoved, .keyDown, .scrollWheel, .leftMouseDragged] {
            check(!StatusDetailsPopoverController.shouldCloseForOutsideEvent(type), "event type \(type.rawValue) does not close the popover")
        }
        let mask = StatusDetailsPopoverController.outsideClickEventMask
        check(mask.contains(.leftMouseDown) && mask.contains(.rightMouseDown) && mask.contains(.otherMouseDown), "global monitor mask covers every mouse button")
        check(!mask.contains(.keyDown) && !mask.contains(.mouseMoved) && !mask.contains(.scrollWheel), "global monitor mask ignores keys, hover and scrolling")
        check(StatusDetailsPopoverController.shouldCloseForNotification(NSWorkspace.activeSpaceDidChangeNotification), "switching Spaces closes the popover")
        check(StatusDetailsPopoverController.shouldCloseForNotification(NSApplication.didResignActiveNotification), "resigning active closes the popover")
        check(!StatusDetailsPopoverController.shouldCloseForNotification(NSApplication.didBecomeActiveNotification), "becoming active does not close the popover")

        let controller = StatusDetailsPopoverController(snapshot: healthyFixture(), popover: LifecyclePopoverFixture())
        var visibility: [Bool] = []
        controller.onVisibilityChange = { visibility.append($0) }
        check(!controller.hasActiveDismissalObservers && !controller.hasActiveEscapeMonitor, "dismissal observers are not installed before showing")
        let button = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        controller.show(relativeTo: button)
        check(controller.isShown, "show marks the popover visible")
        check(visibility == [true], "opening details requests data once")
        check(controller.hasActiveDismissalObservers && controller.hasActiveEscapeMonitor, "show installs global click, space, resign-active and Escape monitors")
        controller.show(relativeTo: button)
        controller.close()
        check(!controller.hasActiveDismissalObservers, "close removes global click, space and resign-active observers")
        check(!controller.isShown, "popover finishes closing")
        check(visibility == [true, false], "duplicate show and closing leave no transient demand")
        check(!controller.hasActiveEscapeMonitor && !controller.hasActiveDismissalObservers, "popoverDidClose removes every monitor")

        controller.show(relativeTo: button)
        check(controller.hasActiveDismissalObservers, "reopening reinstalls observers exactly once")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        spinRunLoop(until: 3) { !controller.isShown }
        check(!controller.hasActiveDismissalObservers && !controller.hasActiveEscapeMonitor, "resign-active notification closes the popover and removes monitors")
        controller.close()
        print("INFO: lifecycle semantics ran with a deterministic NSPopover test double; native presentation needs an active AppKit host")
    }

    private static func spinRunLoop(until seconds: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            let nextEventDeadline = Date().addingTimeInterval(0.05)
            if let event = NSApp.nextEvent(matching: .any, until: nextEventDeadline,
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            } else {
                RunLoop.current.run(mode: .default, before: nextEventDeadline)
            }
        }
    }

    private static let measuredFixture = StatusDetailsSpeed(
        isMeasuring: false,
        rows: [
            .init(name: "WorkBuddy 国际版", value: "86.3 t/s", detail: "deepseek-v4.1-flash · 412 词元"),
            .init(name: "Codex", value: "23.4 t/s", detail: "gpt-6.1-sol · 1280 词元"),
        ],
        measuredAtText: "测于 14:03:22"
    )
    private static let emptyMeasuredFixture = StatusDetailsSpeed(isMeasuring: false, rows: [], measuredAtText: "测于 14:03:22")
    private static let measuringFixture = StatusDetailsSpeed(isMeasuring: true, rows: [], measuredAtText: nil)
    private static let measuringWithResultFixture = StatusDetailsSpeed(
        isMeasuring: true,
        rows: measuredFixture.rows,
        measuredAtText: measuredFixture.measuredAtText
    )

    private static func speedFixture(_ speed: StatusDetailsSpeed) -> StatusDetailsSnapshot {
        var snapshot = healthyFixture()
        snapshot.speed = speed
        return snapshot
    }

    private static func verifySpeedPresentation() {
        let text = StatusDetailsPresentation.speedMeasuredText(Date(timeIntervalSince1970: 1_700_000_000))
        check(text.hasPrefix("测于 ") && text.count == "测于 HH:mm:ss".count && text.dropFirst(3).filter({ $0 == ":" }).count == 2, "measurement timestamp uses 测于 HH:mm:ss (\(text))")
        check(!StatusDetailsSpeed.unmeasured.hasResult && !StatusDetailsSpeed.unmeasured.isMeasuring, "speed starts unmeasured")
        check(healthyFixture().speed == .unmeasured, "snapshots default to the unmeasured speed state")
        check(measuredFixture.hasResult, "a timestamped measurement counts as a result")
        check(speedFixture(measuredFixture) != healthyFixture(), "speed changes make the snapshot re-render")
    }

    private static func verifyIntelligenceButtonState() {
        let card = StatusDetailsSpeedCard()
        let result = CodexModelSwitchResult(
            status: .unsupportedFormat, summary: CodexModelSwitchStatus.unsupportedFormat.message,
            rounds: [], checkedFields: [], sourcePath: nil
        )
        var invocationCount = 0
        var continuation: CheckedContinuation<CodexModelSwitchResult, Never>?
        card.detectIntelligence = { progress in
            invocationCount += 1
            progress(.requesting(index: 1, total: 3))
            return await withCheckedContinuation { continuation = $0 }
        }
        card.intelligenceButton.performClick(nil)
        check(card.intelligenceButton.title == "测智中…" && !card.intelligenceButton.isEnabled,
              "production 测智 button enters its measuring state")
        check(!card.intelligenceCancelButton.isHidden && card.intelligenceCancelButton.title == "取消",
              "production 测智 exposes a cancel control while running")
        spinRunLoop(until: 2) { card.intelligenceResultLabel.stringValue == "正在执行第 1/3 次短请求…" }
        check(card.intelligenceResultLabel.stringValue == "正在执行第 1/3 次短请求…",
              "production 测智 button shows the active request stage")
        card.checkIntelligence()
        check(invocationCount == 1, "consecutive 测智 clicks share one in-flight detection")
        continuation?.resume(returning: result)
        spinRunLoop(until: 2) { card.intelligenceButton.isEnabled }
        check(card.intelligenceButton.title == "测智" && card.intelligenceResultLabel.stringValue == result.status.compactMessage,
              "production 测智 button displays the final compact status")
        check(card.intelligenceCancelButton.isHidden, "cancel control hides after completion")

        var cancellationObserved = false
        card.detectIntelligence = { _ in
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancellationObserved = true
            }
            return CodexModelSwitchResult(
                status: .cancelled, summary: CodexModelSwitchStatus.cancelled.message,
                rounds: [], checkedFields: [], sourcePath: nil
            )
        }
        card.intelligenceButton.performClick(nil)
        spinRunLoop(until: 2) { !card.intelligenceCancelButton.isHidden && card.intelligenceCancelButton.isEnabled }
        card.intelligenceCancelButton.performClick(nil)
        spinRunLoop(until: 2) { card.intelligenceButton.isEnabled }
        check(cancellationObserved && card.intelligenceResultLabel.stringValue == "已取消",
              "cancel control cancels the active probe and displays the cancelled state")
        check(card.intelligenceCancelButton.isHidden, "cancel control hides after cancellation")
    }

    private static func verifyConditionalMetricsVisibility() {
        let controller = StatusDetailsViewController(snapshot: noDataFixture(), opaquePreviewBackground: true)
        let root = previewHost(controller, appearance: .aqua, height: 560)
        let emptyHeight = controller.preferredContentHeight(maxHeight: 620)
        func heading() -> NSTextField? {
            descendants(of: root).first(where: { $0.identifier?.rawValue == "details.sectionHeading" && ($0 as? NSTextField)?.stringValue == "系统概览" }) as? NSTextField
        }
        check(heading()?.isHidden == true, "system summary is hidden when there are no readings")
        check(!descendants(of: root).contains(where: { $0.identifier?.rawValue == "details.metricsEmpty" }), "no-data state does not replace the system summary")

        controller.update(healthyFixture())
        root.layoutSubtreeIfNeeded()
        check(heading()?.isHidden == false, "system summary appears when readings arrive")
        let populatedHeight = controller.preferredContentHeight(maxHeight: 620)
        check(populatedHeight > emptyHeight, "popover content height grows with system readings")

        controller.update(noDataFixture())
        root.layoutSubtreeIfNeeded()
        check(heading()?.isHidden == true, "system summary hides again when readings become unavailable")
        check(controller.preferredContentHeight(maxHeight: 620) == emptyHeight, "popover content height shrinks when readings disappear")
    }

    private static func verifyOtherToolQuotaDisclosure() {
        let controller = StatusDetailsViewController(snapshot: noDataFixture())
        var expandedCount = 0
        var refreshCount = 0
        controller.onExpandOtherToolQuotas = { expandedCount += 1 }
        controller.onRefreshOtherToolQuotas = { refreshCount += 1 }
        controller.view.layoutSubtreeIfNeeded()
        let views = descendants(of: controller.view)
        let toggle = views.first { $0.identifier?.rawValue == "quota.details.toggle" } as? NSButton
        let rows = views.first { $0.identifier?.rawValue == "quota.details.rows" }
        let refresh = views.first { $0.identifier?.rawValue == "quota.details.refresh" } as? NSButton
        check(toggle?.state == .off && rows?.isHidden == true && refresh?.isHidden == true,
              "left-click details initially keeps other tool quota values folded")
        toggle?.performClick(nil)
        check(toggle?.state == .on && rows?.isHidden == false && refresh?.isHidden == false && expandedCount == 1,
              "expanding other tools loads only their cache and exposes an explicit refresh action")
        refresh?.performClick(nil)
        check(refreshCount == 1, "other tool upstream refresh only runs from its explicit button")
        toggle?.performClick(nil)
        check(rows?.isHidden == true, "other tool quota details fold again on the second toggle")
    }

    private static func verifyMagpieAccountPopover() {
        let now = Date()
        let firstKey = MagpieCodexQuotaParser.stableKey(user: "status-fixture-one")
        let secondKey = MagpieCodexQuotaParser.stableKey(user: "status-fixture-two")
        let first = MagpieCodexAccount(
            stableKey: firstKey, displayName: "Codex 账号 · 11AA22", user: "status-fixture-one",
            windows: [
                .init(durationMinutes: 300, remainingPercent: 0, resetsAt: now.addingTimeInterval(1800), observedAt: now),
                .init(durationMinutes: 10_080, remainingPercent: 72, resetsAt: now.addingTimeInterval(86_400), observedAt: now),
            ], readAt: now, issue: nil
        )
        let second = MagpieCodexAccount(
            stableKey: secondKey, displayName: "Codex 账号 · 33BB44", user: "status-fixture-two",
            windows: [
                .init(durationMinutes: 300, remainingPercent: 41, resetsAt: now.addingTimeInterval(2400), observedAt: now),
                .init(durationMinutes: 10_080, remainingPercent: 0, resetsAt: now.addingTimeInterval(90_000), observedAt: now),
            ], readAt: now, issue: nil
        )
        var snapshot = healthyFixture()
        snapshot.magpieAccounts = [second, first]
        snapshot.magpieSelectedAccountKey = secondKey
        let controller = StatusDetailsViewController(snapshot: snapshot)
        var selectedKeys: [String] = []
        var refreshedKeys: [String] = []
        var allRefreshCount = 0
        controller.onSelectMagpieAccount = { selectedKeys.append($0) }
        controller.onRefreshMagpieAccount = { refreshedKeys.append($0) }
        controller.onRefreshMagpieAll = { allRefreshCount += 1 }
        controller.view.layoutSubtreeIfNeeded()
        let views = descendants(of: controller.view)
        let selection = views.first { $0.identifier?.rawValue == "magpie.statusBarAccountSelection" } as? NSPopUpButton
        let firstWindowID = "magpie.account.\(firstKey).window.300"
        let secondWindowID = "magpie.account.\(secondKey).window.10080"
        check(views.contains { $0.identifier?.rawValue == "magpie.account.\(firstKey)" }
              && views.contains { $0.identifier?.rawValue == "magpie.account.\(secondKey)" }
              && views.contains { $0.identifier?.rawValue == firstWindowID }
              && views.contains { $0.identifier?.rawValue == secondWindowID },
              "Magpie first-page popover exposes two distinct accounts with both supported window identifiers")
        check(selection?.selectedItem?.representedObject as? String == secondKey
              && selection?.identifier?.rawValue == "magpie.statusBarAccountSelection",
              "status-bar account choice restores by stable key instead of response order")
        let firstFiveGroup = views.first { $0.identifier?.rawValue == firstWindowID }
        let zeroText = firstFiveGroup.flatMap { descendants(of: $0).first { ($0 as? NSTextField)?.identifier?.rawValue == "quota.value.5 小时" } as? NSTextField }
        check(zeroText?.stringValue == "剩余 0%",
              "a real zero percent remains visible in its account-specific 5-hour card")
        check((views.first { $0.identifier?.rawValue == "details.quotaHeading" } as? NSTextField)?.isHidden == true,
              "Magpie account cards replace the old independent CLI quota card")
        let refresh = views.first { $0.identifier?.rawValue == "magpie.refresh.\(firstKey)" } as? NSButton
        let refreshAll = views.first { $0.identifier?.rawValue == "magpie.refreshAll" } as? NSButton
        selection?.selectItem(withTitle: first.displayName)
        if let selection, let action = selection.action {
            NSApp.sendAction(action, to: selection.target, from: selection)
        }
        refresh?.performClick(nil)
        refreshAll?.performClick(nil)
        check(selectedKeys == [firstKey] && refreshedKeys == [firstKey] && allRefreshCount == 1,
              "the popover offers menu-bar account selection, per-account refresh and all-account refresh")
    }

    private static func healthyFixture() -> StatusDetailsSnapshot {
        StatusDetailsSnapshot(
            modeLabel: "Touch Bar 模式",
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: 68, resetText: "重置于 2 小时后"),
                .init(title: "7 天", remainingPercent: 82, resetText: "重置于 4 天后"),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: "更新于刚刚",
            tokenShortText: "12万",
            tokenExactText: "完整值 123,456",
            tokenUpdatedText: "更新于刚刚",
            tokenIsStale: false,
            metrics: [
                .init(symbol: "cpu", title: "CPU", value: "24%", accessibilityLabel: "CPU 使用率 24%"),
                .init(symbol: "memorychip", title: "内存", value: "8.1/16 GB", accessibilityLabel: "内存使用 8.1/16 GB"),
                .init(symbol: "thermometer.medium", title: "温度", value: "54°C", accessibilityLabel: "CPU 温度 54°C"),
                .init(symbol: "fan", title: "风扇", value: "1,420 RPM", accessibilityLabel: "风扇转速 1,420 RPM"),
            ],
            fanNote: "风扇只读，只显示已采样转速"
        )
    }

    private static func popoverQuotaFixture() -> StatusDetailsSnapshot {
        StatusDetailsSnapshot(
            modeLabel: "菜单栏模式",
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: 61, resetText: "重置于 2 小时后",
                      sourceLabel: "服务端", isStale: false),
                .init(title: "7 天", remainingPercent: 74, resetText: "重置于 4 天后",
                      sourceLabel: "服务端", isStale: false),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: "服务端更新于刚刚",
            tokenShortText: "12万",
            tokenExactText: "完整值 123,456",
            tokenUpdatedText: "更新于刚刚",
            tokenIsStale: false,
            metrics: [],
            fanNote: "风扇能力未知，仅显示已有只读读数",
            quotaDetails: [
                .init(title: "WorkBuddy 国内版 · 合成团队甲", value: "剩余 18 / 20 积分",
                      status: "更新于刚刚"),
                .init(title: "WorkBuddy AI 国际版 · 合成团队乙", value: "预付余额 12.5",
                      status: "旧值保留 · 查询超时"),
                .init(title: "OpenCode Go · GoodBar 保存的密钥", value: "5 小时剩余 0% · 每周剩余 38%",
                      status: "更新于刚刚"),
            ],
            quotaHeading: "Codex · 当前 CLI 账号",
            localQuotaDetails: [
                .init(title: "5 小时 · 本机记录", value: "剩余 48% · 1 小时后重置",
                      status: "更新于 1 分钟前 · 账号归属未确认"),
                .init(title: "7 天 · 本机记录", value: "剩余 73% · 1 天后重置",
                      status: "更新于 2 分钟前 · 账号归属未确认"),
            ]
        )
    }

    private static func localQuotaFixture() -> StatusDetailsSnapshot {
        StatusDetailsSnapshot(
            modeLabel: "菜单栏模式",
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: 0, resetText: "重置于 2 小时后",
                      sourceLabel: "本机记录", isStale: false, sourceUpdatedText: "更新于 1 分钟前"),
                .init(title: "7 天", remainingPercent: 73, resetText: "重置于 4 天后",
                      sourceLabel: "本机记录", isStale: true, sourceUpdatedText: "更新于 13 小时前"),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: "正在读取 Codex 额度…",
            tokenShortText: "12万",
            tokenExactText: "完整值 123,456",
            tokenUpdatedText: "更新于刚刚",
            tokenIsStale: false,
            metrics: [],
            fanNote: "风扇能力未知，仅显示已有只读读数",
            quotaHeading: "Codex · 本机记录（账号范围未确认）",
            quotaReadStatusText: "无法连接 Codex 额度服务，请检查网络后刷新"
        )
    }

    private static func verifyPopoverQuotaScrollAndInitialVisibility() {
        let typical = popoverQuotaFixture()
        let controller = StatusDetailsViewController(snapshot: typical, opaquePreviewBackground: true)
        let root = previewHost(controller, appearance: .aqua, height: 420)
        controller.scrollToTop()
        root.layoutSubtreeIfNeeded()
        let views = descendants(of: root)
        guard let scroll = views.first(where: { $0.identifier?.rawValue == "details.scrollView" }) as? NSScrollView else {
            check(false, "popover quota has a scroll viewport")
            return
        }
        let viewport = scroll.convert(scroll.bounds, to: root)
        for index in typical.quotaDetails.indices {
            guard let title = views.first(where: { $0.identifier?.rawValue == "quota.details.\(index).title" }),
                  let value = views.first(where: { $0.identifier?.rawValue == "quota.details.\(index).value" }) else {
                check(false, "typical configured quota row \(index) exists")
                continue
            }
            let titleFrame = title.convert(title.bounds, to: root)
            let valueFrame = value.convert(value.bounds, to: root)
            check(viewport.contains(titleFrame) && viewport.contains(valueFrame),
                  "the first screen shows typical configured account \(index) and its value")
        }

        var manyAccounts = typical
        manyAccounts.quotaDetails = (0..<12).map { index in
            .init(title: "WorkBuddy · 合成团队 \(index + 1)", value: "剩余 \(20 - index) / 20 积分",
                  status: "更新于刚刚")
        }
        let longController = StatusDetailsViewController(snapshot: manyAccounts, opaquePreviewBackground: true)
        let shortRoot = previewHost(longController, appearance: .darkAqua, height: 420)
        let longViews = descendants(of: shortRoot)
        if let longScroll = longViews.first(where: { $0.identifier?.rawValue == "details.scrollView" }) as? NSScrollView,
           let document = longScroll.documentView {
            check(document.frame.height > longScroll.contentView.bounds.height,
                  "additional accounts extend the scroll document instead of clipping")
            check(longScroll.hasVerticalScroller, "additional account rows remain reachable by scrolling")
            let maxOffset = max(0, document.frame.height - longScroll.contentView.bounds.height)
            longScroll.contentView.scroll(to: NSPoint(x: 0, y: maxOffset))
            longScroll.reflectScrolledClipView(longScroll.contentView)
            check(longScroll.contentView.bounds.origin.y > 0,
                  "the synthetic many-account popover can move past its initial viewport")
        } else {
            check(false, "many-account fixture keeps an NSScrollView document")
        }
    }

    private static func longUnknownFixture() -> StatusDetailsSnapshot {
        StatusDetailsSnapshot(
            modeLabel: "菜单栏模式",
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: 21, resetText: "重置时间未知，稍后再次获取配额数据"),
                .init(title: "7 天", remainingPercent: nil, resetText: "重置时间未知"),
            ],
            quotaIsStale: true,
            quotaAwaitingReset: false,
            quotaUpdatedText: "更新于 8 天前，数据已超过有效期",
            tokenShortText: "9877万",
            tokenExactText: "完整值 98,765,432",
            tokenUpdatedText: "更新于 8 天前",
            tokenIsStale: true,
            metrics: [],
            fanNote: "风扇只读，未采集读数时保持未知，不推断设备有无风扇"
        )
    }

    private static func noDataFixture() -> StatusDetailsSnapshot {
        StatusDetailsSnapshot(
            modeLabel: "菜单栏模式",
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: nil, resetText: "重置时间未知"),
                .init(title: "7 天", remainingPercent: nil, resetText: "重置时间未知"),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: "暂未获取数据",
            tokenShortText: "--",
            tokenExactText: "暂无数据",
            tokenUpdatedText: "暂未采集",
            tokenIsStale: false,
            metrics: [],
            fanNote: "风扇能力未知，仅显示已有只读读数"
        )
    }

    private static func missingFiveHourFixture() -> StatusDetailsSnapshot {
        let base = healthyFixture()
        return StatusDetailsSnapshot(
            modeLabel: base.modeLabel,
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: nil, resetText: "重置时间未知"),
                .init(title: "7 天", remainingPercent: 82, resetText: "重置于 4 天后"),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: base.quotaUpdatedText,
            tokenShortText: base.tokenShortText,
            tokenExactText: base.tokenExactText,
            tokenUpdatedText: base.tokenUpdatedText,
            tokenIsStale: false,
            metrics: base.metrics,
            fanNote: base.fanNote
        )
    }

    private static func awaitingResetFixture() -> StatusDetailsSnapshot {
        let base = noDataFixture()
        return StatusDetailsSnapshot(
            modeLabel: base.modeLabel,
            quotaWindows: base.quotaWindows.map {
                StatusDetailsQuotaWindow(title: $0.title, remainingPercent: nil,
                                         resetText: "重置时间已到，额度待更新", awaitingReset: true)
            },
            quotaIsStale: false,
            quotaAwaitingReset: true,
            quotaUpdatedText: "暂未获取数据",
            tokenShortText: base.tokenShortText,
            tokenExactText: base.tokenExactText,
            tokenUpdatedText: base.tokenUpdatedText,
            tokenIsStale: false,
            metrics: base.metrics,
            fanNote: base.fanNote
        )
    }

    private static func lowQuotaFixture() -> StatusDetailsSnapshot {
        let base = healthyFixture()
        return StatusDetailsSnapshot(
            modeLabel: base.modeLabel,
            quotaWindows: [
                .init(title: "5 小时", remainingPercent: 18, resetText: "重置于 2 小时后"),
                .init(title: "7 天", remainingPercent: 43, resetText: "重置于 4 天后"),
            ],
            quotaIsStale: false,
            quotaAwaitingReset: false,
            quotaUpdatedText: "更新于刚刚",
            tokenShortText: base.tokenShortText,
            tokenExactText: base.tokenExactText,
            tokenUpdatedText: base.tokenUpdatedText,
            tokenIsStale: false,
            metrics: base.metrics,
            fanNote: base.fanNote
        )
    }

    private static func maximumTokenFixture() -> StatusDetailsSnapshot {
        let base = longUnknownFixture()
        return StatusDetailsSnapshot(
            modeLabel: base.modeLabel,
            quotaWindows: base.quotaWindows,
            quotaIsStale: base.quotaIsStale,
            quotaAwaitingReset: base.quotaAwaitingReset,
            quotaUpdatedText: base.quotaUpdatedText,
            tokenShortText: StatusDetailsPresentation.shortTokenText(Int64.max),
            tokenExactText: "完整值 \(StatusDetailsPresentation.exactTokenText(Int64.max))",
            tokenUpdatedText: "更新于 8 天前",
            tokenIsStale: true,
            metrics: base.metrics,
            fanNote: base.fanNote
        )
    }

    private static func verifyViewAndActions(_ snapshot: StatusDetailsSnapshot, appearance: NSAppearance.Name) {
        let controller = StatusDetailsViewController(snapshot: snapshot, opaquePreviewBackground: true)
        let fittedHeight = controller.preferredContentHeight(maxHeight: 620)
        if let scrollView = descendants(of: controller.view).first(where: { $0.identifier?.rawValue == "details.scrollView" }) as? NSScrollView {
            // Force a non-overlay scroller so the test exercises the narrower clip view.
            scrollView.scrollerStyle = .legacy
            scrollView.autohidesScrollers = false
        }
        let root = previewHost(controller, appearance: appearance, height: fittedHeight)
        root.layoutSubtreeIfNeeded()
        controller.scrollToTop()

        let views = descendants(of: root)
        let buttons = views.compactMap { $0 as? NSButton }
        let lowContrastText = views.compactMap { view -> String? in
            guard let field = view as? NSTextField else { return nil }
            let ratio = contrastRatio(field.textColor ?? .labelColor, against: .windowBackgroundColor, appearance: appearance)
            guard ratio < 4.5 else { return nil }
            return "\(field.identifier?.rawValue ?? field.stringValue): \(String(format: "%.2f", ratio)):1"
        }
        check(lowContrastText.isEmpty, "all detail text meets 4.5:1 on \(appearance.rawValue) (\(lowContrastText.joined(separator: ", ")))" )
        let scrollView = views.first(where: { $0.identifier?.rawValue == "details.scrollView" }) as? NSScrollView
        check(fittedHeight >= 360 && fittedHeight <= 620, "content uses its natural height within the screen limit")
        if let brand = views.first(where: { $0.identifier?.rawValue == "details.brand" }) {
            let frame = brand.convert(brand.bounds, to: root)
            check(root.bounds.maxY - frame.maxY <= 24, "document opens at the brand with no top blank space")
        } else {
            check(false, "brand anchors the top of the document")
        }
        check(buttons.contains(where: { $0.identifier?.rawValue == "details.more" }), "more menu entry is available")
        check(buttons.contains(where: { $0.identifier?.rawValue == "details.refresh" }), "refresh entry is available")
        check(buttons.contains(where: { $0.identifier?.rawValue == "details.performance" }), "performance details entry is available")
        check(buttons.contains(where: { $0.identifier?.rawValue == "details.displaySettings" }), "display settings entry is available")
        let quotaHeading = views.first(where: { $0.identifier?.rawValue == "details.quotaHeading" }) as? NSTextField
        check(quotaHeading?.stringValue == snapshot.quotaHeading,
              "quota cards identify whether the source is the current account or the local snapshot")
        let quotaFreshness = views.first(where: { $0.identifier?.rawValue == "details.quotaFreshness" }) as? NSTextField
        if let readStatus = snapshot.quotaReadStatusText {
            check(quotaFreshness?.stringValue == readStatus,
                  "an actionable service failure remains visible while usable local values stay on the cards")
        }
        let forecastSourceNote = views.first(where: { $0.identifier?.rawValue == "details.quotaForecast.sourceNote" }) as? NSTextField
        check(forecastSourceNote?.stringValue.contains("不代表当前 CLI 额度") == true,
              "local history forecast is clearly separated from current CLI quota")
        check(!views.contains(where: { $0.identifier?.rawValue.contains("pomodoro") == true }), "menu-only popover has no Pomodoro entry")
        check(!views.contains(where: { view in
            guard let identifier = view.identifier?.rawValue else { return false }
            return identifier.hasPrefix("workbuddy.") || identifier.hasPrefix("service.")
        }), "activity cards and WorkBuddy monitor buttons are gone")
        check(!views.contains(where: { view in
            guard let field = view as? NSTextField else { return false }
            return ["活动状态", "ChatGPT", "WorkBuddy", "开始监控", "更新会话", "停止监控"].contains(field.stringValue)
        }) && !buttons.contains(where: { ["开始监控", "更新会话", "停止监控"].contains($0.title) }), "activity status section copy is gone")
        if snapshot.metrics.isEmpty {
            let systemHeading = views.first(where: { ($0 as? NSTextField)?.stringValue == "系统概览" })
            check(systemHeading?.isHidden == true, "system summary is hidden when no readings exist")
            check(!views.contains(where: { $0.identifier?.rawValue == "details.metricsEmpty" }), "empty metrics do not create a summary section")
        } else {
            check(views.contains(where: { ($0 as? NSTextField)?.stringValue == "系统概览" && !$0.isHidden }), "system summary appears when readings exist")
        }
        for title in ["5 小时", "7 天"] {
            let value = views.first(where: { $0.identifier?.rawValue == "quota.value.\(title)" })
            let reset = views.first(where: { $0.identifier?.rawValue == "quota.reset.\(title)" })
            check(value != nil && value?.isHidden == false && reset != nil && reset?.isHidden == false,
                  "the \(title) tile and reset state remain visible when its reading is missing")
        }
        if snapshot.quotaHeading.hasPrefix("Codex · 本机记录") {
            for window in snapshot.quotaWindows {
                let secondary = views.first(where: { $0.identifier?.rawValue == "quota.secondary.\(window.title)" }) as? NSTextField
                let value = views.first(where: { $0.identifier?.rawValue == "quota.value.\(window.title)" }) as? NSTextField
                check(secondary?.stringValue.contains("本机记录") == true
                      && secondary?.stringValue.contains(window.sourceUpdatedText ?? "") == true
                      && value?.stringValue.contains("\(window.remainingPercent ?? -1)%") == true,
                      "local fallback card retains its actual value, source and update time")
            }
        }
        let localQuotaGroup = views.first(where: { $0.identifier?.rawValue == "quota.local.group" })
        check(localQuotaGroup?.isHidden == snapshot.localQuotaDetails.isEmpty,
              "local history is a separate compact section when current server quota is present")
        let localValueFields = views.compactMap { view -> NSTextField? in
            guard let field = view as? NSTextField,
                  field.identifier?.rawValue.hasPrefix("quota.local.") == true,
                  field.identifier?.rawValue.hasSuffix(".value") == true else { return nil }
            return field
        }
        check(localValueFields.map(\.stringValue) == snapshot.localQuotaDetails.map(\.value),
              "server cards do not consume or replace the independent local history values")
        if snapshot.quotaWindows.allSatisfy({ $0.remainingPercent == nil }) {
            let value = views.first(where: { $0.identifier?.rawValue == "quota.value.5 小时" }) as? NSTextField
            let detail = views.first(where: { $0.identifier?.rawValue == "quota.secondary.5 小时" }) as? NSTextField
            let expected = snapshot.quotaAwaitingReset ? "额度待更新" : "暂无数据"
            check(value?.stringValue == "--" && detail?.stringValue.contains(expected) == true,
                  "both unavailable cards distinguish waiting after reset from missing data without inventing zero")
        }
        let quotaDetailsGroup = views.first(where: { $0.identifier?.rawValue == "quota.details.group" })
        check(quotaDetailsGroup?.isHidden == false,
              "other tool quotas remain available behind a collapsed disclosure")
        let quotaDetailsToggle = views.first(where: { $0.identifier?.rawValue == "quota.details.toggle" }) as? NSButton
        check(quotaDetailsToggle?.state == .off,
              "other tool quota disclosure is collapsed by default")
        let detailValueFields = views.compactMap { view -> NSTextField? in
            guard let field = view as? NSTextField,
                  field.identifier?.rawValue.hasPrefix("quota.details.") == true,
                  field.identifier?.rawValue.hasSuffix(".value") == true else { return nil }
            return field
        }
        check(detailValueFields.map(\.stringValue) == snapshot.quotaDetails.map(\.value),
              "configured tools show actual synthetic quota values and units in order")
        if !snapshot.quotaDetails.isEmpty, let scrollView,
           let tokenHeading = views.first(where: { ($0 as? NSTextField)?.stringValue == "今日 Token" }),
           let lastDetail = views.first(where: { $0.identifier?.rawValue == "quota.details.\(snapshot.quotaDetails.count - 1).value" }) {
            let lastFrame = lastDetail.convert(lastDetail.bounds, to: root)
            let tokenFrame = tokenHeading.convert(tokenHeading.bounds, to: root)
            check(lastFrame.minY > tokenFrame.maxY, "other account quotas appear before today’s Token section")
            check(scrollView.hasVerticalScroller, "multiple account quota rows remain in the scroll document")
            let lastTitle = views.first(where: { $0.identifier?.rawValue == "quota.details.0.title" })
            if let lastTitle {
                let frame = lastTitle.convert(lastTitle.bounds, to: root)
                check(frame.minY >= 0 && frame.maxY <= root.bounds.maxY,
                      "the usual configured accounts are visible from the top of the popover")
            }
        }
        if let healthyValue = views.first(where: { $0.identifier?.rawValue == "quota.value.5 小时" }) as? NSTextField,
           snapshot.quotaWindows.first(where: { $0.title == "5 小时" })?.remainingPercent == 68 {
            check(healthyValue.textColor?.isEqual(NSColor.labelColor) == true, "healthy quota uses high-contrast label color")
        }
        if let lowWarning = views.first(where: { $0.identifier?.rawValue == "quota.warning.5 小时" }) as? NSImageView,
           snapshot.quotaWindows.first(where: { $0.title == "5 小时" })?.remainingPercent == 18 {
            check(!lowWarning.isHidden && lowWarning.contentTintColor?.isEqual(NSColor.systemRed) == true, "low fresh quota has a semantic warning icon")
        }
        if let lowValue = views.first(where: { $0.identifier?.rawValue == "quota.value.5 小时" }) as? NSTextField,
           snapshot.quotaWindows.first(where: { $0.title == "5 小时" })?.remainingPercent == 18 {
            check(lowValue.textColor?.isEqual(NSColor.labelColor) == true, "low quota percentage keeps high-contrast text")
        }
        if let mediumWarning = views.first(where: { $0.identifier?.rawValue == "quota.warning.7 天" }) as? NSImageView,
           snapshot.quotaWindows.first(where: { $0.title == "7 天" })?.remainingPercent == 43 {
            check(!mediumWarning.isHidden && mediumWarning.contentTintColor?.isEqual(NSColor.systemOrange) == true, "moderate quota warning uses the warning palette")
        }
        if let staleWarning = views.first(where: { $0.identifier?.rawValue == "quota.warning.5 小时" }) as? NSImageView,
           snapshot.quotaIsStale {
            check(staleWarning.isHidden, "historical quota does not look like a current warning")
        }
        if let tokenValue = views.first(where: { $0.identifier?.rawValue == "details.tokenValue" }) as? NSButton,
           let tokenDetails = views.first(where: { $0.identifier?.rawValue == "details.tokenDetails" }) {
            let valueFrame = tokenValue.convert(tokenValue.bounds, to: root)
            let detailsFrame = tokenDetails.convert(tokenDetails.bounds, to: root)
            check(valueFrame.maxX <= detailsFrame.minX + 1, "compact token button and details do not overlap")
            let expectedFreshness = StatusDetailsPresentation.tokenFreshnessText(
                updatedText: snapshot.tokenUpdatedText,
                stale: snapshot.tokenIsStale,
                hasValue: StatusDetailsPresentation.tokenCopyText(from: snapshot.tokenExactText) != nil
            ) ?? ""
            let freshness = views.first(where: { $0.identifier?.rawValue == "details.tokenFreshness" }) as? NSTextField
            check(freshness?.stringValue == expectedFreshness && freshness?.isHidden == expectedFreshness.isEmpty, "token freshness only appears when stale or unknown")
            check(tokenValue.isEnabled == (StatusDetailsPresentation.tokenCopyText(from: snapshot.tokenExactText) != nil), "token copy button is enabled only when a full count exists")
            check((tokenValue.accessibilityLabel()?.contains("复制完整 Token 数") ?? false) == (snapshot.tokenExactText != "暂无数据"), "token button exposes its copy action accessibly")
            if snapshot.tokenShortText.count > 7 {
                check(tokenValue.font?.pointSize == 24, "long token total uses the compact size while remaining visible")
            }
        }
        let measureButton = buttons.first(where: { $0.identifier?.rawValue == "speed.measure" })
        check(measureButton != nil, "AI 速度 card exposes a measure button")
        let speedTitle = views.first(where: { $0.identifier?.rawValue == "speed.title" }) as? NSTextField
        check(speedTitle?.stringValue == "AI 速度", "speed card keeps one stable AI 速度 label")
        check(!views.contains(where: { $0.identifier?.rawValue == "details.sectionHeading" && ($0 as? NSTextField)?.stringValue == "AI 速度" }), "speed card has no competing external heading")
        if let measureButton {
            check(measureButton.title == (snapshot.speed.isMeasuring ? "测速中…" : "测速"), "measure button title follows the measuring state (\(measureButton.title))")
            check(measureButton.isEnabled == !snapshot.speed.isMeasuring, "measure button is disabled only while measuring")
            check(measureButton.image != nil && measureButton.imagePosition == .imageLeading, "measure button carries a speedometer symbol")
            check(measureButton.focusRingType == .default && measureButton.toolTip?.isEmpty == false, "measure button keeps focus ring and help")
        }
        let strings = views.compactMap { ($0 as? NSTextField).flatMap { $0.isHidden ? nil : $0.stringValue } }
        if snapshot.speed.hasResult {
            check(strings.contains(snapshot.speed.measuredAtText ?? ""), "measured speed shows its 测于 timestamp")
            if snapshot.speed.rows.isEmpty {
                check(strings.contains("未找到可用速度，请检查近期会话记录是否可读"), "no speed result has actionable empty-state guidance")
            } else {
                check(snapshot.speed.rows.allSatisfy { strings.contains($0.name) && strings.contains($0.value) }, "every measured source shows its name and speed")
                check(!strings.contains("未找到可用速度，请检查近期会话记录是否可读"), "measured rows replace the empty-state copy")
            }
            check(!strings.contains("未测速"), "measured state no longer says 未测速")
        } else {
            check(strings.contains("AI 速度") && !strings.contains("未测速"), "initial and measuring states show only the AI 速度 row label")
            check(views.first(where: { $0.identifier?.rawValue == "speed.detail" })?.isHidden == true, "unmeasured speed card stays on one line")
            check(!strings.contains(where: { $0.hasPrefix("测于 ") }), "unmeasured card has no timestamp")
        }
        check(buttons.filter { $0.identifier?.rawValue.hasPrefix("details.") == true }.allSatisfy { $0.focusRingType == .default }, "fixed footer retains native keyboard focus rings")
        if let footer = buttons.first(where: { $0.identifier?.rawValue == "details.more" }), let scrollView {
            let footerFrame = footer.convert(footer.bounds, to: root)
            let scrollFrame = scrollView.convert(scrollView.bounds, to: root)
            check(footerFrame.minY >= 0 && footerFrame.maxY <= root.bounds.maxY, "fixed footer remains fully visible within the panel")
            check(scrollFrame.minY >= footerFrame.maxY + 7, "scroll area ends above the fixed footer without overlap")
            let clipWidth = scrollView.contentView.bounds.width
            let documentWidth = scrollView.documentView?.frame.width ?? .greatestFiniteMagnitude
            check(documentWidth <= clipWidth + 0.5, "document width fits the scroll clip even with a forced legacy scroller")
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            root.layoutSubtreeIfNeeded()
            let overlayClipWidth = scrollView.contentView.bounds.width
            let overlayDocumentWidth = scrollView.documentView?.frame.width ?? .greatestFiniteMagnitude
            check(abs(overlayClipWidth - 416) < 0.5 && abs(overlayDocumentWidth - overlayClipWidth) < 0.5, "overlay scroller leaves the full 416pt width to the document")
            verifyLayout(views: descendants(of: root), root: root)
        }
        check(controller.hasVerticalScroller, "long status content remains reachable by scrolling")
        let overflowingViews = views.compactMap { view -> String? in
            var ancestor: NSView? = view
            while let candidate = ancestor {
                if candidate.isHidden { return nil }
                ancestor = candidate.superview
            }
            let frame = view.convert(view.bounds, to: root)
            guard frame.minX < -1 || frame.maxX > root.bounds.maxX + 1 else { return nil }
            let parentFrame = view.superview.map { NSStringFromRect($0.convert($0.bounds, to: root)) } ?? "none"
            return "\(view.identifier?.rawValue ?? String(describing: type(of: view)))=\(NSStringFromRect(frame)), parent=\(parentFrame)"
        }
        check(overflowingViews.isEmpty, "long text and actions remain within the popover width (\(overflowingViews.joined(separator: ", ")))")

        var invoked: [String] = []
        controller.onMore = { invoked.append("more") }
        controller.onRefresh = { invoked.append("refresh") }
        controller.onPerformanceDetails = { invoked.append("performance") }
        controller.onDisplaySettings = { invoked.append("settings") }
        controller.onMeasureSpeed = { invoked.append("speed") }
        var copiedToken: String?
        controller.onCopyToken = { copiedToken = $0 }
        if let tokenButton = buttons.first(where: { $0.identifier?.rawValue == "details.tokenValue" }),
           tokenButton.isEnabled, let action = tokenButton.action, let target = tokenButton.target {
            _ = NSApp.sendAction(action, to: target, from: tokenButton)
        }
        let expectedCopyText = StatusDetailsPresentation.tokenCopyText(from: snapshot.tokenExactText)
        check(copiedToken == expectedCopyText, "token button routes the full decimal count to the copy owner")
        let copyFeedback = views.first(where: { $0.identifier?.rawValue == "details.tokenCopyFeedback" }) as? NSTextField
        check(copyFeedback?.stringValue == (expectedCopyText == nil ? "" : "已复制") && copyFeedback?.isHidden == (expectedCopyText == nil), "copy action gives brief visible feedback")
        if let measureButton, measureButton.isEnabled, let action = measureButton.action, let target = measureButton.target {
            _ = NSApp.sendAction(action, to: target, from: measureButton)
        }
        for name in ["details.more", "details.refresh", "details.performance", "details.displaySettings"] {
            if let button = buttons.first(where: { $0.identifier?.rawValue == name }),
               let action = button.action, let target = button.target {
                _ = NSApp.sendAction(action, to: target, from: button)
            } else {
                check(false, "\(name) action routes")
            }
        }
        let expectedInvocations = ["more", "performance", "refresh", "settings"] + (snapshot.speed.isMeasuring ? [] : ["speed"])
        check(invoked.sorted() == expectedInvocations.sorted(), "footer and measure actions route to their owners (\(invoked.sorted()))")
    }

    private static func verifyLayout(views: [NSView], root: NSView) {
        func frame(_ view: NSView) -> NSRect { view.alignmentRect(forFrame: view.convert(view.bounds, to: root)) }
        func named(_ identifier: String) -> [NSView] { views.filter { $0.identifier?.rawValue == identifier } }
        func isVisible(_ view: NSView) -> Bool {
            var current: NSView? = view
            while let candidate = current {
                if candidate.isHidden { return false }
                current = candidate.superview
            }
            return true
        }
        func enclosingCard(_ view: NSView) -> NSView? {
            var current = view.superview
            while let candidate = current {
                if candidate.identifier?.rawValue == "details.card" { return candidate }
                current = candidate.superview
            }
            return nil
        }
        let cards = (named("details.card") + views.filter { String(describing: type(of: $0)).hasSuffix("Card") }).filter(isVisible)
        let leftEdge = cards.map { frame($0).minX }.min() ?? -1
        let rightEdge = cards.map { frame($0).maxX }.max() ?? -1
        check(abs(leftEdge - 16) < 0.5 && abs(root.bounds.maxX - rightEdge - 16) < 0.5, "left and right margins are both 16pt (left \(leftEdge), right \(root.bounds.maxX - rightEdge))")
        let headings = named("details.sectionHeading").compactMap { $0 as? NSTextField }.filter(isVisible)
        let hasSystemReadings = !named("details.metrics").isEmpty && isVisible(named("details.metrics")[0])
        check(headings.count == (hasSystemReadings ? 2 : 1), "section headings follow available system readings")
        let expectedHeadings = hasSystemReadings ? ["今日 Token", "系统概览"] : ["今日 Token"]
        check(headings.map(\.stringValue) == expectedHeadings,
              "Token and system headings follow the quota summary (\(headings.map(\.stringValue)))")
        let quotaHeading = named("details.quotaHeading").compactMap { $0 as? NSTextField }.first
        check(quotaHeading?.stringValue.isEmpty == false,
              "the Codex heading and source remain visible independently from the section headings")
        check(headings.allSatisfy { abs(frame($0).minX - 16) < 0.5 }, "section headings share the card left edge \(headings.map { frame($0).minX })")
        check(headings.allSatisfy { ($0.font?.pointSize ?? 99) <= 12 && ($0.font?.pointSize ?? 0) >= 11 }, "section headings use 11-12pt semibold")
        for heading in headings {
            let headingFrame = frame(heading)
            let below = cards.map(frame).filter { $0.maxY <= headingFrame.minY + 0.5 }.map(\.maxY).max()
            let above = cards.map(frame).filter { $0.minY >= headingFrame.maxY - 0.5 }.map(\.minY).min()
            guard let below, let above else { continue }
            let gapToContent = headingFrame.minY - below
            let gapFromPrevious = above - headingFrame.maxY
            check(gapFromPrevious > gapToContent, "\(heading.stringValue) has more space above (\(gapFromPrevious)) than below (\(gapToContent))")
        }
        let quotaValues = ["5 小时", "7 天"].compactMap { title in named("quota.value.\(title)").first }.filter(isVisible).map(frame)
        let quotaResets = ["5 小时", "7 天"].compactMap { title in named("quota.reset.\(title)").first }.filter(isVisible).map(frame)
        if quotaValues.count == 2, quotaResets.count == 2 {
            check(abs(quotaValues[0].minY - quotaValues[1].minY) < 0.5 && abs(quotaValues[0].height - quotaValues[1].height) < 0.5, "quota value rows align across both cards")
            check(abs(quotaResets[0].maxY - quotaResets[1].maxY) < 0.5, "quota reset rows align across both cards")
        } else if quotaValues.count == 1 && quotaResets.count == 1,
                  let sevenDay = named("quota.value.7 天").first,
                  let card = enclosingCard(sevenDay) {
            check(abs(frame(card).width - (root.bounds.width - 32)) < 0.5, "missing 5h tile leaves the 7d card at full width")
        } else {
            check(false, "a 7d quota card remains present")
        }
        if let value = named("details.tokenValue").first.map(frame), let details = named("details.tokenDetails").first.map(frame) {
            check(abs(value.midY - details.midY) <= 1.5, "token total is vertically centered against its details")
        }
        if let tokenHeading = headings.first(where: { $0.stringValue == "今日 Token" }).map(frame),
           let speedTitle = named("speed.title").first.map(frame) {
            check(tokenHeading.minY > speedTitle.minY, "AI speed card follows the Token section")
            if let systemHeading = headings.first(where: { $0.stringValue == "系统概览" }).map(frame) {
                check(speedTitle.minY > systemHeading.minY, "AI speed card precedes the system summary")
            }
        }
        if let title = named("speed.title").first.map(frame), let measure = named("speed.measure").first.map(frame) {
            check(abs(title.midY - measure.midY) <= 1.5, "speed title and measure button share a centerline")
            if let intelligence = named("speed.intelligence").first.map(frame) {
                check(abs(measure.midY - intelligence.midY) <= 1.5, "speed and intelligence buttons share a centerline")
                check(abs(root.bounds.maxX - 16 - 12 - intelligence.maxX) < 1.5, "intelligence button is right-aligned inside the card padding")
                check(intelligence.minX > measure.maxX, "测智 is placed beside 测速")
            } else {
                check(abs(root.bounds.maxX - 16 - 12 - measure.maxX) < 1.5, "measure button is right-aligned inside the card padding")
            }
            check(abs(measure.width - 96) < 0.5, "measure button keeps a fixed width across 测速 and 测速中…")
        } else {
            check(false, "speed title and measure button are present")
        }
        let speedRowNames = named("speed.row.name").map(frame)
        let speedRowValues = named("speed.row.value").map(frame)
        check(speedRowNames.count == speedRowValues.count, "every speed row has a name and a value")
        check(zip(speedRowNames, speedRowValues).allSatisfy { abs($0.midY - $1.midY) <= 1.5 && abs(root.bounds.maxX - 28 - $1.maxX) < 1.5 && $0.maxX <= $1.minX }, "speed rows right-align their values without overlapping names")
        if let card = cards.first(where: { String(describing: type(of: $0)).hasSuffix("SpeedCard") }), let title = named("speed.title").first.map(frame) {
            check(abs(title.minX - frame(card).minX - 12 - 16 - 6) < 1.5, "speed title follows the icon inside the 12pt card padding")
        }
        let buttons = views.compactMap { $0 as? NSButton }
        let footerIDs = ["details.performance", "details.displaySettings", "details.refresh", "details.more"]
        let footer = footerIDs.compactMap { id in buttons.first(where: { $0.identifier?.rawValue == id }) }
        if footer.count == 4 {
            let heights = footer.map { frame($0).height }
            check(heights.allSatisfy { abs($0 - heights[0]) < 0.5 }, "footer buttons share one control height")
            let sorted = footer.map(frame).sorted { $0.minX < $1.minX }
            let gaps = zip(sorted, sorted.dropFirst()).map { $1.minX - $0.maxX }
            check(gaps.allSatisfy { $0 >= 6 }, "footer buttons keep at least 6pt spacing (\(gaps))")
            check(abs(sorted.first!.minX - 16) < 0.5 && abs(root.bounds.maxX - sorted.last!.maxX - 16) < 0.5, "footer buttons use the same 16pt margins")
            for button in footer.suffix(2) {
                check(button.title.isEmpty && button.toolTip?.isEmpty == false && button.accessibilityLabel()?.isEmpty == false, "icon-only \(button.identifier?.rawValue ?? "") keeps tooltip and accessibility label")
            }
        } else {
            check(false, "footer buttons are present")
        }
    }

    private static func render(_ snapshot: StatusDetailsSnapshot, appearance: NSAppearance.Name, name: String) {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STATUS_DETAILS_PREVIEW_DIR"] ?? "/private/tmp/goodbar-031-preview", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                check(false, "preview output does not overwrite an existing screenshot: \(name)")
                return
            }
            let controller = StatusDetailsViewController(snapshot: snapshot, opaquePreviewBackground: true)
            let height = controller.preferredContentHeight(maxHeight: 620)
            let host = previewHost(controller, appearance: appearance, height: height)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                check(false, "preview hierarchy has no cacheable bitmap")
                return
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                check(false, "preview hierarchy could not be encoded as PNG")
                return
            }
            try data.write(to: destination, options: .atomic)
            check(hasVisiblePixels(in: rep), "preview contains rendered interface pixels")
            print("PREVIEW: \(destination.path)")
        } catch {
            check(false, "preview render failed: \(error.localizedDescription)")
        }
    }

    private static func previewHost(
        _ controller: StatusDetailsViewController,
        appearance: NSAppearance.Name,
        height: CGFloat
    ) -> NSView {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 416, height: height))
        host.appearance = NSAppearance(named: appearance)
        let content = controller.view
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        host.layoutSubtreeIfNeeded()
        return host
    }

    private static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants(of:))
    }

    private static func hasVisiblePixels(in rep: NSBitmapImageRep) -> Bool {
        for y in stride(from: 20, to: rep.pixelsHigh - 20, by: 24) {
            for x in stride(from: 20, to: rep.pixelsWide - 20, by: 24) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent + color.greenComponent + color.blueComponent > 0.03 {
                    return true
                }
            }
        }
        return false
    }

    private static func contrastRatio(
        _ foreground: NSColor,
        against background: NSColor,
        appearance appearanceName: NSAppearance.Name
    ) -> Double {
        guard let appearance = NSAppearance(named: appearanceName) else { return 0 }
        var ratio = 0.0
        appearance.performAsCurrentDrawingAppearance {
            guard let foreground = foreground.usingColorSpace(.deviceRGB),
                  let background = background.usingColorSpace(.deviceRGB),
                  background.alphaComponent >= 0.999
            else { return }

            let alpha = Double(foreground.alphaComponent)
            func composited(_ foregroundComponent: CGFloat, _ backgroundComponent: CGFloat) -> Double {
                Double(foregroundComponent) * alpha + Double(backgroundComponent) * (1 - alpha)
            }
            func luminance(red: Double, green: Double, blue: Double) -> Double {
                func linear(_ component: Double) -> Double {
                    return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(red)
                    + 0.7152 * linear(green)
                    + 0.0722 * linear(blue)
            }

            let foregroundLuminance = luminance(
                red: composited(foreground.redComponent, background.redComponent),
                green: composited(foreground.greenComponent, background.greenComponent),
                blue: composited(foreground.blueComponent, background.blueComponent)
            )
            let backgroundLuminance = luminance(
                red: Double(background.redComponent),
                green: Double(background.greenComponent),
                blue: Double(background.blueComponent)
            )
            let lighter = max(foregroundLuminance, backgroundLuminance)
            let darker = min(foregroundLuminance, backgroundLuminance)
            ratio = (lighter + 0.05) / (darker + 0.05)
        }
        return ratio
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        if condition() {
            print("PASS: \(label)")
        } else {
            failures += 1
            fputs("FAIL: \(label)\n", stderr)
        }
    }
}
