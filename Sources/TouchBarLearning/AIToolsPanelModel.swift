import Combine
import Foundation

enum AIToolsPage: String, CaseIterable, Identifiable {
    case quota = "AI 额度面板"
    // The paused check-in implementation remains in the project, but is not a
    // navigable trial feature.
    case checkIn = "签到"

    static let visibleCases: [Self] = [.quota]
    var id: Self { self }
}

struct AIToolQuotaState {
    var reading: AIToolQuotaReading?
    var isRefreshing = false
    var scopeIsConfirmed = false
    var issue: AIToolReadError?
    var cooldownUntil: Date?
}

struct AIToolsRefreshPreferences: Equatable, Sendable {
    var automaticRefreshEnabled = false
    var intervalMinutes = 15

    static let supportedIntervals = [5, 15, 30, 60]
}

@MainActor
protocol AIToolsRefreshSettingsStore {
    func load() throws -> AIToolsRefreshPreferences
    func save(_ preferences: AIToolsRefreshPreferences) throws
}

@MainActor
struct UserDefaultsAIToolsRefreshSettings: AIToolsRefreshSettingsStore {
    private let defaults: UserDefaults
    private let enabledKey = "aiTools.quota.automaticRefreshEnabled"
    private let intervalKey = "aiTools.quota.refreshIntervalMinutes"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() throws -> AIToolsRefreshPreferences {
        let interval = defaults.object(forKey: intervalKey) as? Int ?? 15
        return AIToolsRefreshPreferences(
            automaticRefreshEnabled: defaults.object(forKey: enabledKey) as? Bool ?? false,
            intervalMinutes: AIToolsRefreshPreferences.supportedIntervals.contains(interval) ? interval : 15
        )
    }

    func save(_ preferences: AIToolsRefreshPreferences) throws {
        guard AIToolsRefreshPreferences.supportedIntervals.contains(preferences.intervalMinutes) else {
            throw AIToolReadError.invalidResponse
        }
        defaults.set(preferences.automaticRefreshEnabled, forKey: enabledKey)
        defaults.set(preferences.intervalMinutes, forKey: intervalKey)
    }
}

struct AIToolsSources: Sendable {
    let codexQuota: @Sendable () async throws -> CodexQuotaReading
    let openCodeQuota: @Sendable (String) async throws -> [AIToolQuotaWindow]

    static func live() -> Self {
        let codex = CodexToolsClient.live()
        let openCode = OpenCodeToolsClient.live()
        return Self(
            codexQuota: { try await codex.readRateLimits() },
            openCodeQuota: { try await openCode.readGoQuota(apiKey: $0) }
        )
    }
}

@MainActor
protocol OpenCodeGoKeyStore {
    func load() throws -> String?
    func save(_ key: String?) throws
}

@MainActor
final class AIToolsPanelModel: ObservableObject {
    private struct CachedMagpieAccount: Codable {
        var stableKey: String
        var displayName: String
        var windows: [MagpieCodexWindow]
        var readAt: Date?
    }

    @Published private(set) var magpieAccounts: [MagpieCodexAccount] = []
    @Published private(set) var magpieIssue: String?
    @Published private(set) var magpieReadStatusText = "等待读取 Magpie 缓存"
    @Published var page: AIToolsPage = .quota
    @Published private(set) var isRefreshingQuota = false
    @Published private(set) var codexQuota = AIToolQuotaState()
    @Published var modelSwitchWorkerID = ""
    @Published var modelSwitchParentID = ""
    @Published var modelSwitchPrimaryModel = ""
    @Published var modelSwitchAlternateModel = ""
    @Published private(set) var modelSwitchResult = CodexModelSwitchResult.empty()
    @Published private(set) var modelSwitchProgress = ""
    @Published private(set) var isRunningModelSwitch = false
    @Published private(set) var openCodeQuota = AIToolQuotaState()
    @Published private(set) var hasOpenCodeKey = false
    @Published private(set) var openCodeKeyUnavailable = false
    @Published private(set) var keyNotice: String?
    @Published private(set) var automaticRefreshEnabled = false
    @Published private(set) var refreshIntervalMinutes = 15
    @Published private(set) var refreshSettingsNotice: String?
    let workBuddyAccounts: WorkBuddyQuotaAccounts
    var onQuotaChange: (() -> Void)?

    private let sources: AIToolsSources
    private let openCodeKeys: any OpenCodeGoKeyStore
    private let codexLocalReading: () -> AIToolQuotaReading?
    private let now: () -> Date
    private let refreshSettings: any AIToolsRefreshSettingsStore
    private var openCodeRevision = 0
    private var codexRefreshTask: Task<Void, Never>?
    private var codexRefreshGeneration = 0
    private var codexReadingsByAccount: [String: AIToolQuotaReading] = [:]
    private var openCodeRefreshTask: Task<Void, Never>?
    private var openCodeRefreshGeneration = 0
    private var quotaRefreshTask: Task<Void, Never>?
    private var quotaRefreshGeneration = 0
    private var automaticRefreshTask: Task<Void, Never>?
    private var popoverQuotaTask: Task<Void, Never>?
    private var modelSwitchTask: Task<Void, Never>?
    private var modelSwitchGeneration = 0

    private let onDemandFreshnessInterval: TimeInterval = 5 * 60
    private let magpie: any MagpieCodexQuotaSource
    private let magpieCacheDefaults: UserDefaults
    private var magpieReadTask: Task<Void, Never>?
    private var magpieReadAt: Date?
    private var magpieResetRefreshAttempted: [String: (resetAt: Date, attemptedAt: Date, mayRetry: Bool)] = [:]
    private let selectedMagpieAccountDefaultsKey = "magpie.codex.selectedAccount"
    private let magpieCacheDefaultsKey = "magpie.codex.quotaHistory.v1"

    init(sources: AIToolsSources, openCodeKeys: any OpenCodeGoKeyStore, workBuddyAccounts: WorkBuddyQuotaAccounts,
         codexLocalReading: @escaping () -> AIToolQuotaReading?,
         refreshSettings: (any AIToolsRefreshSettingsStore)? = nil,
         magpieSource: (any MagpieCodexQuotaSource)? = nil,
         magpieCacheDefaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.sources = sources
        self.openCodeKeys = openCodeKeys
        self.workBuddyAccounts = workBuddyAccounts
        self.codexLocalReading = codexLocalReading
        let resolvedRefreshSettings = refreshSettings ?? UserDefaultsAIToolsRefreshSettings()
        self.refreshSettings = resolvedRefreshSettings
        self.magpie = magpieSource ?? MagpieCodexQuotaClient()
        self.magpieCacheDefaults = magpieCacheDefaults
        self.now = now
        magpieAccounts = Self.readMagpieHistory(from: magpieCacheDefaults.data(forKey: magpieCacheDefaultsKey))
        do {
            let preferences = try resolvedRefreshSettings.load()
            automaticRefreshEnabled = preferences.automaticRefreshEnabled
            refreshIntervalMinutes = preferences.intervalMinutes
            if automaticRefreshEnabled { restartAutomaticRefresh() }
        } catch {
            refreshSettingsNotice = "无法读取自动刷新设置；当前按手动刷新运行"
        }
    }

    var codexLocalHistory: AIToolQuotaReading? {
        guard codexQuota.scopeIsConfirmed,
              let currentAccount = codexQuota.reading?.accountID, !currentAccount.isEmpty,
              let local = codexLocalReading(), local.isLocalRecord,
              local.accountID == currentAccount else { return nil }
        return local
    }

    func prepareQuotaPage() async {
        await workBuddyAccounts.load()
        if !hasOpenCodeKey && !openCodeKeyUnavailable { checkOpenCodeKeyStatus() }
        await refreshMagpieCache()
    }

    func prepareOtherToolQuotaCache() async {
        await workBuddyAccounts.load()
        if !hasOpenCodeKey && !openCodeKeyUnavailable { checkOpenCodeKeyStatus() }
        onQuotaChange?()
    }

    func refreshOtherToolQuotas() async {
        await prepareOtherToolQuotaCache()
        async let workBuddy: Void = workBuddyAccounts.refreshAll()
        async let openCode: Void = refreshOpenCode()
        _ = await (workBuddy, openCode)
        onQuotaChange?()
    }

    func refreshMagpieCache() async {
        if let magpieReadTask { await magpieReadTask.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let cards = try await self.magpie.cachedCards()
                self.mergeMagpie(cards)
                self.magpieReadAt = self.now()
                self.magpieIssue = nil
                self.magpieReadStatusText = "已读取 Magpie 缓存"
                self.onQuotaChange?()
                let stale = self.magpieAccounts.filter(\.needsRefresh)
                if !stale.isEmpty { _ = await self.refreshMagpieAccounts(stale) }
            } catch {
                self.magpieIssue = "无法连接本机 Magpie"
                self.magpieReadStatusText = "Magpie 不可用，保留历史读数"
                self.setMagpieIssue("读取失败，保留历史读数", for: Set(self.magpieAccounts.map(\.stableKey)))
                self.onQuotaChange?()
            }
        }
        magpieReadTask = task
        await task.value
        magpieReadTask = nil
    }

    func refreshMagpieAccount(_ key: String) async {
        if let account = magpieAccounts.first(where: { $0.stableKey == key }), account.user == nil {
            await refreshMagpieCache()
        }
        guard let account = magpieAccounts.first(where: { $0.stableKey == key }) else { return }
        _ = await refreshMagpieAccounts([account])
    }

    func refreshMagpieAll() async {
        if magpieAccounts.isEmpty || magpieAccounts.contains(where: { $0.user == nil }) {
            await refreshMagpieCache()
        }
        _ = await refreshMagpieAccounts(magpieAccounts)
    }

    func refreshMagpieAfterResetIfNeeded() async {
        let timestamp = now()
        let due = magpieAccounts.filter { account in
            guard let reset = account.windows.compactMap(\.resetsAt).filter({ $0 <= timestamp }).max() else { return false }
            guard let previous = magpieResetRefreshAttempted[account.stableKey] else { return true }
            return previous.resetAt != reset
                || (previous.mayRetry && timestamp.timeIntervalSince(previous.attemptedAt) >= 30)
        }
        guard !due.isEmpty else { return }
        for account in due {
            let reset = account.windows.compactMap(\.resetsAt).filter { $0 <= timestamp }.max() ?? timestamp
            magpieResetRefreshAttempted[account.stableKey] = (reset, timestamp, false)
        }
        let result = await refreshMagpieAccounts(due)
        for key in result.failedKeys.union(result.deferredKeys) {
            guard let state = magpieResetRefreshAttempted[key] else { continue }
            magpieResetRefreshAttempted[key] = (state.resetAt, state.attemptedAt, true)
        }
    }

    var selectedMagpieAccount: MagpieCodexAccount? {
        let saved = selectedMagpieAccountKey
        return magpieAccounts.first(where: { $0.stableKey == saved }) ?? magpieAccounts.first
    }

    var selectedMagpieAccountKey: String? {
        magpieCacheDefaults.string(forKey: selectedMagpieAccountDefaultsKey)
    }

    func selectMagpieAccount(_ key: String) {
        guard magpieAccounts.contains(where: { $0.stableKey == key }) else { return }
        magpieCacheDefaults.set(key, forKey: selectedMagpieAccountDefaultsKey)
        onQuotaChange?()
    }

    private func refreshMagpieAccounts(_ accounts: [MagpieCodexAccount]) async -> MagpieRefreshResult {
        guard !accounts.isEmpty else { return MagpieRefreshResult() }
        let result = await magpie.refreshAccounts(accounts)
        mergeMagpie(result.readings)
        if !result.refreshedKeys.isEmpty {
            magpieReadStatusText = "已向 Magpie 刷新额度"
        } else if !result.deferredKeys.isEmpty {
            magpieReadStatusText = "Magpie 刷新处于短时冷却"
        } else if !result.failedKeys.isEmpty {
            magpieReadStatusText = "Magpie 刷新失败，保留历史读数"
        } else {
            magpieReadStatusText = "已读取 Magpie 缓存"
        }
        if !result.failedKeys.isEmpty {
            setMagpieIssue("刷新未完成", for: result.failedKeys)
            magpieIssue = "部分 Magpie 账号未能刷新"
        } else {
            magpieIssue = nil
        }
        if !result.deferredKeys.isEmpty {
            setMagpieIssue("刷新受短时冷却限制", for: result.deferredKeys)
        }
        magpieReadAt = now()
        onQuotaChange?()
        return result
    }

    private func mergeMagpie(_ incoming: [MagpieCodexAccount]) {
        var current = Dictionary(uniqueKeysWithValues: magpieAccounts.map { ($0.stableKey, $0) })
        for account in incoming {
            guard let previous = current[account.stableKey] else {
                current[account.stableKey] = account
                continue
            }
            var windows: [Int: MagpieCodexWindow] = [:]
            for window in previous.windows {
                if (windows[window.durationMinutes]?.observedAt ?? .distantPast) <= window.observedAt {
                    windows[window.durationMinutes] = window
                }
            }
            for window in account.windows {
                guard let old = windows[window.durationMinutes], old.observedAt > window.observedAt else {
                    windows[window.durationMinutes] = window
                    continue
                }
            }
            current[account.stableKey] = MagpieCodexAccount(
                stableKey: account.stableKey,
                displayName: account.displayName,
                user: account.user ?? previous.user,
                windows: windows.values.sorted { $0.durationMinutes < $1.durationMinutes },
                readAt: maxDate(previous.readAt, account.readAt),
                issue: account.issue
            )
        }
        magpieAccounts = current.values.sorted { $0.stableKey < $1.stableKey }
        persistMagpieHistory()
    }

    private func setMagpieIssue(_ issue: String, for keys: Set<String>) {
        magpieAccounts = magpieAccounts.map { account in
            guard keys.contains(account.stableKey) else { return account }
            return MagpieCodexAccount(stableKey: account.stableKey, displayName: account.displayName,
                                      user: account.user, windows: account.windows,
                                      readAt: account.readAt, issue: issue)
        }
    }

    private func persistMagpieHistory() {
        let values = magpieAccounts.map {
            CachedMagpieAccount(stableKey: $0.stableKey, displayName: $0.displayName,
                                windows: $0.windows, readAt: $0.readAt)
        }
        guard let data = try? JSONEncoder().encode(values) else { return }
        magpieCacheDefaults.set(data, forKey: magpieCacheDefaultsKey)
    }

    private static func readMagpieHistory(from data: Data?) -> [MagpieCodexAccount] {
        guard let data, let values = try? JSONDecoder().decode([CachedMagpieAccount].self, from: data) else { return [] }
        return values.map {
            MagpieCodexAccount(stableKey: $0.stableKey, displayName: $0.displayName, user: nil,
                               windows: $0.windows, readAt: $0.readAt, issue: nil)
        }.sorted { $0.stableKey < $1.stableKey }
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (left?, right?): return max(left, right)
        case let (left?, nil): return left
        case let (nil, right?): return right
        case (nil, nil): return nil
        }
    }

    func checkOpenCodeKeyStatus() { loadOpenCodeKeyStatus() }

    func refresh(_ page: AIToolsPage) async {
        switch page {
        case .quota:
            await prepareQuotaPage()
        case .checkIn: break
        }
    }

    /// Opening the status popover is an explicit user read. It loads only
    /// missing or expired quota snapshots and shares each provider's existing
    /// in-flight task with the panel and the saved background timer.
    func refreshQuotaForPopover() async {
        if let existing = popoverQuotaTask { await existing.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.refreshMagpieCache()
            self.onQuotaChange?()
        }
        popoverQuotaTask = task
        await task.value
        popoverQuotaTask = nil
    }

    private func shouldRefreshOnDemand(_ state: AIToolQuotaState) -> Bool {
        if let until = state.cooldownUntil, until > now() { return false }
        guard state.scopeIsConfirmed, let collectedAt = state.reading?.collectedAt else { return true }
        return now().timeIntervalSince(collectedAt) >= onDemandFreshnessInterval
    }

    private func shouldRefreshOnDemand(_ reading: AIToolQuotaReading?) -> Bool {
        guard let reading, let collectedAt = reading.collectedAt else { return true }
        return now().timeIntervalSince(collectedAt) >= onDemandFreshnessInterval
    }

    private func refreshCodexIfNeededForPopover() async {
        guard shouldRefreshOnDemand(codexQuota) else { return }
        await refreshCodex()
    }

    private func refreshOpenCodeIfNeededForPopover() async {
        guard hasOpenCodeKey, !openCodeKeyUnavailable,
              shouldRefreshOnDemand(openCodeQuota.reading) else { return }
        await refreshOpenCode()
    }

    func refreshQuota() async {
        if let existing = quotaRefreshTask {
            await existing.value
            return
        }
        quotaRefreshGeneration += 1
        let generation = quotaRefreshGeneration
        isRefreshingQuota = true
        let task = Task { [weak self] in
            guard let self else { return }
            async let codex: Void = self.refreshMagpieAll()
            async let openCode: Void = self.refreshOpenCode()
            await self.workBuddyAccounts.load()
            await self.workBuddyAccounts.refreshAll()
            _ = await (codex, openCode)
            if self.quotaRefreshGeneration == generation {
                self.quotaRefreshTask = nil
                self.isRefreshingQuota = false
            }
        }
        quotaRefreshTask = task
        await task.value
    }

    func refreshAllQuota() async { await refreshQuota() }

    func runModelSwitchCheck() async {
        guard !isRunningModelSwitch else { return }
        modelSwitchGeneration += 1
        let generation = modelSwitchGeneration
        isRunningModelSwitch = true
        modelSwitchProgress = CodexProbeProgress.preflight.message
        modelSwitchResult = CodexModelSwitchResult(status: .running,
            summary: CodexModelSwitchStatus.running.message, rounds: [], checkedFields: [], sourcePath: nil)
        let task = Task { [weak self] in
            let result = await CodexActiveModelProbe().run { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.modelSwitchGeneration == generation else { return }
                    self.modelSwitchProgress = progress.message
                }
            }
            guard let self, self.modelSwitchGeneration == generation else { return }
            self.modelSwitchResult = result
            self.modelSwitchProgress = result.displayMessage
            self.isRunningModelSwitch = false
            self.modelSwitchTask = nil
        }
        modelSwitchTask = task
        await task.value
    }

    func cancelModelSwitchCheck() {
        guard isRunningModelSwitch else { return }
        modelSwitchGeneration += 1
        modelSwitchTask?.cancel()
        modelSwitchTask = nil
        isRunningModelSwitch = false
        modelSwitchProgress = CodexModelSwitchStatus.cancelled.compactMessage
        modelSwitchResult = CodexModelSwitchResult(status: .cancelled,
            summary: CodexModelSwitchStatus.cancelled.message, rounds: [], checkedFields: [], sourcePath: nil)
    }


    /// The scheduler and its tests share this gate with the persisted preference.
    /// Opening or navigating to the quota page never enters this path.
    func automaticRefreshTick() async {
        guard automaticRefreshEnabled else { return }
        await refreshAllQuota()
    }

    func refreshCodex() async {
        if let existing = codexRefreshTask { await existing.value; return }
        if let until = codexQuota.cooldownUntil, until > now() { return }
        codexRefreshGeneration += 1
        let generation = codexRefreshGeneration
        codexQuota.isRefreshing = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performCodexRefresh()
            if self.codexRefreshGeneration == generation {
                self.codexRefreshTask = nil
                self.codexQuota.isRefreshing = false
                self.onQuotaChange?()
            }
        }
        codexRefreshTask = task
        await task.value
    }

    private func performCodexRefresh() async {
        do {
            let response = try await sources.codexQuota()
            let accountID = Self.normalizedAccountID(response.accountID)
            let observedAt = now()
            guard !response.windows.isEmpty else {
                if let accountID, let previous = codexReadingsByAccount[accountID] {
                    codexQuota.reading = previous
                    codexQuota.scopeIsConfirmed = true
                } else {
                    codexQuota.scopeIsConfirmed = false
                }
                codexQuota.issue = .unsupported
                codexQuota.cooldownUntil = nil
                return
            }

            let freshWindows = response.windows.map { $0.observed(at: observedAt) }
            let previous = accountID.flatMap { codexReadingsByAccount[$0] }
            let windows = Self.mergingCodexWindows(freshWindows, with: previous?.windows)
            let reading = AIToolQuotaReading(windows: windows, collectedAt: observedAt,
                                             isLocalRecord: false, accountID: accountID)
            codexQuota.reading = reading
            codexQuota.scopeIsConfirmed = true
            if let accountID { codexReadingsByAccount[accountID] = reading }
            codexQuota.issue = nil
            codexQuota.cooldownUntil = nil
        } catch {
            let issue = error as? AIToolReadError ?? .failed
            codexQuota.scopeIsConfirmed = false
            codexQuota.issue = issue
            codexQuota.cooldownUntil = cooldown(for: issue)
        }
    }

    private static func normalizedAccountID(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private static func mergingCodexWindows(_ fresh: [AIToolQuotaWindow],
                                             with previous: [AIToolQuotaWindow]?) -> [AIToolQuotaWindow] {
        guard let previous else { return fresh }
        let refreshedDurations = Set(fresh.compactMap(\.windowDurationMinutes))
        let supportedDurations: Set<Int> = [300, 10_080]
        let retained = previous.filter { window in
            guard let duration = window.windowDurationMinutes, supportedDurations.contains(duration) else {
                return false
            }
            return !refreshedDurations.contains(duration)
        }
        return fresh + retained
    }

    func refreshOpenCode() async {
        if let existing = openCodeRefreshTask { await existing.value; return }
        if let until = openCodeQuota.cooldownUntil, until > now() { return }
        let revision = openCodeRevision
        openCodeRefreshGeneration += 1
        let generation = openCodeRefreshGeneration
        openCodeQuota.isRefreshing = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performOpenCodeRefresh(revision: revision)
            if self.openCodeRefreshGeneration == generation {
                self.openCodeRefreshTask = nil
                self.openCodeQuota.isRefreshing = false
                self.onQuotaChange?()
            }
        }
        openCodeRefreshTask = task
        await task.value
    }

    private func performOpenCodeRefresh(revision: Int) async {
        guard revision == openCodeRevision, !Task.isCancelled else { return }
        let key: String?
        do {
            key = try openCodeKeys.load()
            guard revision == openCodeRevision, !Task.isCancelled else { return }
            openCodeKeyUnavailable = false
            keyNotice = nil
        } catch {
            guard revision == openCodeRevision else { return }
            openCodeKeyUnavailable = true
            keyNotice = "GoodBar 已保存的 OpenCode Go 密钥目前无法访问"
            openCodeQuota.issue = .failed
            return
        }
        hasOpenCodeKey = key != nil
        guard let key else {
            openCodeQuota = AIToolQuotaState()
            return
        }

        do {
            let windows = try await sources.openCodeQuota(key)
            guard revision == openCodeRevision, !Task.isCancelled else { return }
            guard !windows.isEmpty else { throw AIToolReadError.unsupported }
            openCodeQuota.reading = AIToolQuotaReading(windows: windows, collectedAt: now(), isLocalRecord: false)
            openCodeQuota.issue = nil
            openCodeQuota.cooldownUntil = nil
        } catch {
            guard revision == openCodeRevision else { return }
            let issue = error as? AIToolReadError ?? .failed
            openCodeQuota.issue = issue
            openCodeQuota.cooldownUntil = cooldown(for: issue)
        }
    }

    @discardableResult
    func saveOpenCodeKey(_ input: String?) -> Bool {
        let key = input?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key, key.isEmpty || key.utf8.count > 1_024 || key.utf8.contains(where: { !(33...126).contains($0) }) {
            keyNotice = "请输入有效的 OpenCode Go API Key"
            return false
        }
        do {
            try openCodeKeys.save(key)
            openCodeRevision += 1
            openCodeRefreshGeneration += 1
            openCodeRefreshTask?.cancel()
            openCodeRefreshTask = nil
            hasOpenCodeKey = key != nil
            openCodeKeyUnavailable = false
            openCodeQuota = AIToolQuotaState()
            keyNotice = nil
            return true
        } catch {
            keyNotice = "无法保存 OpenCode Go 密钥"
            return false
        }
    }

    @discardableResult
    func setAutomaticRefreshEnabled(_ enabled: Bool) -> Bool {
        var preferences = AIToolsRefreshPreferences(automaticRefreshEnabled: automaticRefreshEnabled,
                                                    intervalMinutes: refreshIntervalMinutes)
        preferences.automaticRefreshEnabled = enabled
        return saveRefreshPreferences(preferences)
    }

    @discardableResult
    func setRefreshIntervalMinutes(_ minutes: Int) -> Bool {
        var preferences = AIToolsRefreshPreferences(automaticRefreshEnabled: automaticRefreshEnabled,
                                                    intervalMinutes: refreshIntervalMinutes)
        preferences.intervalMinutes = minutes
        return saveRefreshPreferences(preferences)
    }

    private func saveRefreshPreferences(_ preferences: AIToolsRefreshPreferences) -> Bool {
        guard AIToolsRefreshPreferences.supportedIntervals.contains(preferences.intervalMinutes) else { return false }
        do {
            try refreshSettings.save(preferences)
            automaticRefreshEnabled = preferences.automaticRefreshEnabled
            refreshIntervalMinutes = preferences.intervalMinutes
            refreshSettingsNotice = nil
            restartAutomaticRefresh()
            return true
        } catch {
            refreshSettingsNotice = "无法保存自动刷新设置"
            return false
        }
    }

    private func restartAutomaticRefresh() {
        automaticRefreshTask?.cancel()
        automaticRefreshTask = nil
        guard automaticRefreshEnabled else { return }
        let interval = refreshIntervalMinutes
        automaticRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval * 60)) }
                catch { return }
                guard let self else { return }
                await self.automaticRefreshTick()
            }
        }
    }

    private func cooldown(for issue: AIToolReadError) -> Date? {
        guard case .rateLimited(let date) = issue else { return nil }
        return date ?? now().addingTimeInterval(60)
    }

    private func loadOpenCodeKeyStatus() {
        do {
            hasOpenCodeKey = try openCodeKeys.load() != nil
            openCodeKeyUnavailable = false
            keyNotice = nil
        } catch {
            hasOpenCodeKey = false
            openCodeKeyUnavailable = true
            keyNotice = "GoodBar 已保存的 OpenCode Go 密钥目前无法访问"
        }
    }

}
