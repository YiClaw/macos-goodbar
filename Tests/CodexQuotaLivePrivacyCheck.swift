import AppKit
import Foundation

@MainActor
@main
private struct CodexQuotaLivePrivacyCheck {
    private final class MenuFixture: NSObject {
        @objc func openQuota(_ sender: NSMenuItem) {}
    }

    private struct UnavailableOpenCodeKeys: OpenCodeGoKeyStore {
        func load() throws -> String? { nil }
        func save(_ key: String?) throws {}
    }

    static func main() async {
        let applicationDefaults = UserDefaults(suiteName: "io.github.yihuirui.goodbar") ?? .standard
        let refreshEnabledPreferencePresent = applicationDefaults.object(
            forKey: "aiTools.quota.automaticRefreshEnabled"
        ) != nil
        let refreshIntervalPreferencePresent = applicationDefaults.object(
            forKey: "aiTools.quota.refreshIntervalMinutes"
        ) != nil
        let source = GoodBarCodexQuotaSource.live(
            processDirectory: URL(fileURLWithPath: "/", isDirectory: true),
            bundleDirectory: URL(fileURLWithPath: CommandLine.arguments.dropFirst().first
                ?? "/Applications/GoodBar.app", isDirectory: true)
        )
        let accounts = WorkBuddyQuotaAccounts(vault: WorkBuddyQuotaKeychain(), service: WorkBuddyQuotaAPI.live())
        let model = AIToolsPanelModel(
            sources: source,
            openCodeKeys: UnavailableOpenCodeKeys(),
            workBuddyAccounts: accounts,
            codexLocalReading: { nil },
            refreshSettings: UserDefaultsAIToolsRefreshSettings(defaults: applicationDefaults)
        )
        await model.refreshCodex()

        let now = Date()
        let reading = model.codexQuota.reading
        let windows = StatusDetailsPresentation.codexQuotaWindows(
            serverReading: reading,
            serverScopeConfirmed: model.codexQuota.scopeIsConfirmed,
            serverIssue: model.codexQuota.issue,
            now: now
        )
        let populated = windows.filter { $0.remainingPercent != nil }
        let awaitingReset = populated.isEmpty && windows.contains(where: \.awaitingReset)
        let details = StatusDetailsSnapshot(
            modeLabel: "菜单栏模式",
            quotaWindows: windows,
            quotaIsStale: !populated.isEmpty && populated.allSatisfy { $0.isStale ?? true },
            quotaAwaitingReset: awaitingReset,
            quotaUpdatedText: reading?.collectedAt == nil ? "暂未获取数据" : "已读取",
            tokenShortText: "--",
            tokenExactText: "暂无数据",
            tokenUpdatedText: "暂未采集",
            tokenIsStale: false,
            metrics: [],
            fanNote: "",
            quotaHeading: model.codexQuota.scopeIsConfirmed ? "Codex · 当前 CLI 账号" : "Codex · 当前账号范围待确认",
            quotaReadStatusText: StatusDetailsPresentation.codexReadStatusText(
                isRefreshing: model.codexQuota.isRefreshing,
                issue: model.codexQuota.issue
            )
        )
        let controller = StatusDetailsViewController(snapshot: details)
        controller.view.layoutSubtreeIfNeeded()
        let fields = descendants(of: controller.view).reduce(into: [String: NSTextField]()) { result, view in
            guard let identifier = view.identifier?.rawValue, let field = view as? NSTextField else { return }
            result[identifier] = field
        }

        let fiveHour = reading?.windows.first { $0.windowDurationMinutes == 300 }
        let sevenDay = reading?.windows.first { $0.windowDurationMinutes == 10_080 }
        let fiveHourView = windows.first { $0.title == "5 小时" }
        let sevenDayView = windows.first { $0.title == "7 天" }
        let quotaFieldsReady = model.codexQuota.scopeIsConfirmed
            && reading?.accountID?.isEmpty == false
            && fiveHour != nil
            && sevenDay != nil
            && fiveHour?.resetsAt.map { $0 > now } == true
            && sevenDay?.resetsAt.map { $0 > now } == true
            && fiveHourView?.remainingPercent != nil
            && sevenDayView?.remainingPercent != nil
            && fiveHourView?.isStale == false
            && sevenDayView?.isStale == false
            && fields["quota.value.5 小时"]?.stringValue.contains("%") == true
            && fields["quota.value.7 天"]?.stringValue.contains("%") == true
            && fields["quota.reset.5 小时"]?.stringValue.contains("重置") == true
            && fields["quota.reset.7 天"]?.stringValue.contains("重置") == true
        print("diagnostic_completed=true")
        print("refresh_preferences_explicitly_configured=\(refreshEnabledPreferencePresent || refreshIntervalPreferencePresent)")
        print("codex_response_confirmed=\(model.codexQuota.scopeIsConfirmed)")
        print("codex_account_scope_present=\(reading?.accountID?.isEmpty == false)")
        print("codex_issue=\(issueName(model.codexQuota.issue))")
        printWindow("5h", window: fiveHour, field: fields["quota.value.5 小时"], reset: fields["quota.reset.5 小时"])
        printWindow("7d", window: sevenDay, field: fields["quota.value.7 天"], reset: fields["quota.reset.7 天"])
        print("launchservices_root_resolver_anchor_safe=\(rootResolverAnchorIsSafe())")
        print("project_cwd_exclusion_preserved=\(projectResolverAnchorIsPreserved())")
        print("shared_quota_menu_helper_direct=\(quotaMenuEntryHelperWorks())")
        print("live_quota_gate_passed=\(quotaFieldsReady)")
        if !quotaFieldsReady { exit(2) }
    }

    private static func printWindow(_ key: String, window: AIToolQuotaWindow?,
                                    field: NSTextField?, reset: NSTextField?) {
        let fieldText = field?.stringValue ?? ""
        let resetText = reset?.stringValue ?? ""
        print("codex_\(key)_window_present=\(window != nil)")
        print("codex_\(key)_percent_rendered=\(fieldText.contains("剩余 ") && fieldText.contains("%"))")
        print("codex_\(key)_reset_timestamp_present=\(window?.resetsAt != nil)")
        print("codex_\(key)_reset_rendered=\(!resetText.isEmpty && !resetText.contains("重置时间未知"))")
        print("codex_\(key)_fresh=\(window?.observedAt.map { Date().timeIntervalSince($0) < 5 * 60 } ?? false)")
    }

    private static func issueName(_ issue: AIToolReadError?) -> String {
        guard let issue else { return "none" }
        switch issue {
        case .unavailable: return "unavailable"
        case .timedOut: return "timed_out"
        case .invalidResponse: return "invalid_response"
        case .needsAuthorization: return "needs_authorization"
        case .unsupported: return "unsupported"
        case .failed: return "failed"
        case .networkUnavailable: return "network_unavailable"
        case .rateLimited: return "rate_limited"
        }
    }

    private static func quotaMenuEntryHelperWorks() -> Bool {
        let menu = NSMenu(title: "GoodBar status")
        let target = MenuFixture()
        let item = AIToolsMenu.addQuotaItem(to: menu, target: target, action: #selector(MenuFixture.openQuota(_:)))
        return menu.items.count == 1 && menu.items.first === item
            && item.title == "额度…" && item.submenu == nil
    }

    private static func rootResolverAnchorIsSafe() -> Bool {
        let bundle = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first
            ?? "/Applications/GoodBar.app", isDirectory: true)
        return GoodBarCodexQuotaSource.resolverExclusionDirectory(
            processDirectory: URL(fileURLWithPath: "/", isDirectory: true),
            bundleDirectory: bundle
        ) == bundle.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func projectResolverAnchorIsPreserved() -> Bool {
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return GoodBarCodexQuotaSource.resolverExclusionDirectory(
            processDirectory: project,
            bundleDirectory: URL(fileURLWithPath: "/Applications/GoodBar.app", isDirectory: true)
        ) == project.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants(of:))
    }
}
