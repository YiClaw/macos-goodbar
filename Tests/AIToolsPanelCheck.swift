import Combine
import Foundation

private func expect(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
}

@MainActor
private final class MemoryGoKeys: OpenCodeGoKeyStore {
    var key: String?
    var failLoad = false

    func load() throws -> String? {
        if failLoad { throw AIToolReadError.failed }
        return key
    }
    func save(_ key: String?) throws { self.key = key }
}

@MainActor
private final class MemoryRefreshSettings: AIToolsRefreshSettingsStore {
    var value = AIToolsRefreshPreferences()
    func load() throws -> AIToolsRefreshPreferences { value }
    func save(_ preferences: AIToolsRefreshPreferences) throws { value = preferences }
}

private actor FixtureMagpieQuotaSource: MagpieCodexQuotaSource {
    private var cards: [MagpieCodexAccount]
    private var failures: Set<String>
    private var refreshCounts: [String: Int] = [:]

    init(cards: [MagpieCodexAccount] = [], failures: Set<String> = []) {
        self.cards = cards
        self.failures = failures
    }

    func cachedCards() async throws -> [MagpieCodexAccount] { cards }

    func replaceCards(_ cards: [MagpieCodexAccount], failures: Set<String> = []) {
        self.cards = cards
        self.failures = failures
    }

    func refreshAccounts(_ accounts: [MagpieCodexAccount]) async -> MagpieRefreshResult {
        for account in accounts { refreshCounts[account.stableKey, default: 0] += 1 }
        return MagpieRefreshResult(readings: accounts.filter { !failures.contains($0.stableKey) },
                                   failedKeys: Set(accounts.map(\.stableKey).filter(failures.contains)))
    }

    func refreshCount(for key: String) -> Int { refreshCounts[key, default: 0] }
}

private func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: "GoodBar.MagpieTests.\(UUID().uuidString)")!
}

private actor MagpieTransportFixture {
    private var holdRefresh = false
    private var refreshContinuation: CheckedContinuation<Void, Never>?
    private var refreshWaiter: CheckedContinuation<Void, Never>?
    private(set) var getCount = 0
    private(set) var postCount = 0
    private(set) var capturedTargetIsEncoded = false
    private var failSecondAccount = false

    func setHoldRefresh(_ value: Bool) { holdRefresh = value }
    func setFailSecondAccount(_ value: Bool) { failSecondAccount = value }

    func waitForRefresh() async {
        if refreshContinuation != nil { return }
        await withCheckedContinuation { refreshWaiter = $0 }
    }

    func releaseRefresh() { refreshContinuation?.resume(); refreshContinuation = nil }

    func respond(method: String, path: String) async throws -> Data {
        if method == "GET" {
            getCount += 1
            return Self.cards(readAt: "2026-12-28T00:00:00Z")
        }
        postCount += 1
        capturedTargetIsEncoded = path.contains("user=fixture%2Baccount%40example.test")
        if holdRefresh {
            holdRefresh = false
            refreshWaiter?.resume()
            refreshWaiter = nil
            await withCheckedContinuation { refreshContinuation = $0 }
        }
        if failSecondAccount && path.contains("fixture-second%40example.test") {
            throw AIToolReadError.networkUnavailable
        }
        return Self.cards(readAt: "2026-12-28T00:01:00Z", reversed: true)
    }

    private static func cards(readAt: String, reversed: Bool = false) -> Data {
        let first = #"{"provider":"codex","user":"fixture+account@example.test","readAt":"\#(readAt)","windows":[{"name":"5 hours","used":40,"resetsAt":"2026-12-28T04:00:00Z"},{"name":"7 days","used":20,"resetsAt":"2027-01-04T00:00:00Z"}]}"#
        let second = #"{"provider":"codex","user":"fixture-second@example.test","readAt":"\#(readAt)","windows":[{"name":"7 days","used":80,"resetsAt":"2027-01-04T00:00:00Z"},{"name":"5 hours","used":0,"resetsAt":"2026-12-28T04:00:00Z"}]}"#
        let values = reversed ? second + "," + first : first + "," + second
        return Data("{\"data\":[\(values)]}".utf8)
    }
}

private struct FixtureVault: WorkBuddyQuotaVault {
    let account: WorkBuddyAccount

    func load(allowInteraction: Bool) async throws -> WorkBuddyAccountList { .init(accounts: [account], unreadableCount: 0) }
    func insert(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws {}
    func update(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws {}
    func remove(_ id: WorkBuddyAccountID, allowInteraction: Bool) async throws {}
}

private actor HeldFixtureVault: WorkBuddyQuotaVault {
    let account: WorkBuddyAccount
    private(set) var loadCount = 0
    private var loadContinuation: CheckedContinuation<Void, Never>?
    private var loadWaiter: CheckedContinuation<Void, Never>?

    init(account: WorkBuddyAccount) { self.account = account }

    func load(allowInteraction: Bool) async throws -> WorkBuddyAccountList {
        loadCount += 1
        loadWaiter?.resume()
        loadWaiter = nil
        await withCheckedContinuation { loadContinuation = $0 }
        return .init(accounts: [account], unreadableCount: 0)
    }

    func waitForLoad() async {
        if loadContinuation != nil { return }
        await withCheckedContinuation { loadWaiter = $0 }
    }

    func completeLoad() { loadContinuation?.resume(); loadContinuation = nil }
    func insert(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws {}
    func update(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws {}
    func remove(_ id: WorkBuddyAccountID, allowInteraction: Bool) async throws {}
}

private actor FixtureMeter: WorkBuddyQuotaService {
    private(set) var reads = 0
    private var nextRateLimit: WorkBuddyQuotaRateLimit?

    func failNextQuota(until date: Date) { nextRateLimit = WorkBuddyQuotaRateLimit(retryAt: date) }

    func authorize(_ product: WorkBuddyProduct, openBrowser: @MainActor (URL) -> Bool) async throws -> WorkBuddyAccount {
        fatalError("Opening the overview must not authorize accounts")
    }

    func renew(_ account: WorkBuddyAccount) async throws -> WorkBuddyCredential {
        fatalError("The synthetic credential remains valid")
    }

    func quota(for account: WorkBuddyAccount) async throws -> WorkBuddyQuota {
        reads += 1
        if let nextRateLimit {
            self.nextRateLimit = nil
            throw nextRateLimit
        }
        return .init(credit: .init(remaining: 18, limit: 20, used: 2), prepaid: nil,
                     unlimited: false, resetsAt: nil, creditsExpireAt: nil, updatedAt: .distantFuture)
    }
}

private actor FixtureSources {
    private var codexIssue: AIToolReadError?
    private var codexAccountID: String? = "codex-fixture"
    private var codexWindows = [
        AIToolQuotaWindow(label: "5小时", remainingPercent: 71, resetsAt: nil, windowDurationMinutes: 300),
        AIToolQuotaWindow(label: "7天", remainingPercent: 29, resetsAt: nil, windowDurationMinutes: 10_080),
    ]
    private(set) var codexReadCount = 0
    private var holdCodex = false
    private var codexReadContinuation: CheckedContinuation<Void, Never>?
    private var codexWaiter: CheckedContinuation<Void, Never>?
    private(set) var queriedKeys: [String] = []
    private var suspendedGo: CheckedContinuation<[AIToolQuotaWindow], Never>?
    private var goWaiter: CheckedContinuation<Void, Never>?
    static let goWindow = AIToolQuotaWindow(label: "5小时", remainingPercent: 80, resetsAt: nil)

    func setCodexIssue(_ issue: AIToolReadError?) { codexIssue = issue }
    func setCodexWindows(_ windows: [AIToolQuotaWindow]) { codexWindows = windows }
    func setCodexAccountID(_ accountID: String?) { codexAccountID = accountID }
    func holdNextCodexRead() { holdCodex = true }

    func codex() async throws -> CodexQuotaReading {
        codexReadCount += 1
        if holdCodex {
            holdCodex = false
            codexWaiter?.resume()
            codexWaiter = nil
            await withCheckedContinuation { codexReadContinuation = $0 }
        }
        if let codexIssue { throw codexIssue }
        return CodexQuotaReading(accountID: codexAccountID, windows: codexWindows)
    }

    func waitForCodexRead() async {
        if codexReadContinuation != nil { return }
        await withCheckedContinuation { codexWaiter = $0 }
    }

    func completeCodexRead() { codexReadContinuation?.resume(); codexReadContinuation = nil }

    func openCode(_ key: String) async -> [AIToolQuotaWindow] {
        queriedKeys.append(key)
        return await withCheckedContinuation { continuation in
            suspendedGo = continuation
            goWaiter?.resume()
            goWaiter = nil
        }
    }

    func waitForOpenCodeRead() async {
        if suspendedGo != nil { return }
        await withCheckedContinuation { goWaiter = $0 }
    }

    func completeOpenCodeRead() {
        suspendedGo?.resume(returning: [Self.goWindow])
        suspendedGo = nil
    }

    func queryCount() -> Int { queriedKeys.count }

}

@main
struct AIToolsPanelCheck {
    @MainActor
    static func main() async {
        await verifyMagpieQuotaPath()
        expect(AIToolsPage.visibleCases == [.quota], "Only the quota page remains a top-level AI tools entry")
        let now = Date(timeIntervalSince1970: 1_798_500_000)
        let history = AIToolQuotaReading(windows: [
            AIToolQuotaWindow(label: "5小时", remainingPercent: 11, resetsAt: nil, windowDurationMinutes: 300,
                              observedAt: now.addingTimeInterval(-60))
        ], collectedAt: now.addingTimeInterval(-60), isLocalRecord: true, accountID: "codex-fixture")
        let fixtures = FixtureSources()
        let keys = MemoryGoKeys()
        let meter = FixtureMeter()
        let account = WorkBuddyAccount(id: .init(product: .domestic, uid: "fixture", enterpriseID: nil), name: "Test fixture",
                                       credential: .init(accessToken: "synthetic", refreshToken: nil,
                                                         expiresAt: nil, refreshExpiresAt: nil, domain: "fixture"))
        let workBuddy = WorkBuddyQuotaAccounts(vault: FixtureVault(account: account), service: meter)
        var popoverAccountChanges = 0
        var managementAccountChanges = 0
        let popoverObserver = workBuddy.addChangeObserver { popoverAccountChanges += 1 }
        let managementObserver = workBuddy.addChangeObserver { managementAccountChanges += 1 }
        defer {
            workBuddy.removeChangeObserver(popoverObserver)
            workBuddy.removeChangeObserver(managementObserver)
        }
        let refreshSettings = MemoryRefreshSettings()
        var workBuddyChanges = 0
        let workBuddyObserver = workBuddy.objectWillChange.sink { workBuddyChanges += 1 }
        defer { workBuddyObserver.cancel() }
        let model = AIToolsPanelModel(
            sources: AIToolsSources(codexQuota: { try await fixtures.codex() },
                                    openCodeQuota: { await fixtures.openCode($0) }),
            openCodeKeys: keys, workBuddyAccounts: workBuddy,
            codexLocalReading: { history }, refreshSettings: refreshSettings,
            magpieSource: FixtureMagpieQuotaSource(), magpieCacheDefaults: isolatedDefaults(), now: { now }
        )

        expect(!model.automaticRefreshEnabled, "Timed refresh must default to manual")
        await model.automaticRefreshTick()
        let disabledTickMeterReads = await meter.reads
        let disabledTickCodexReads = await fixtures.codexReadCount
        expect(!workBuddy.isLoaded && disabledTickMeterReads == 0 && disabledTickCodexReads == 0,
               "A disabled scheduler tick must not load accounts or query a provider")
        await model.refresh(.quota)
        expect(workBuddy.isLoaded && workBuddyChanges > 0, "Opening quota should load and publish saved WorkBuddy accounts")
        expect(popoverAccountChanges > 0 && managementAccountChanges > 0,
               "popover and account-management observers both receive shared account updates")
        let automaticMeterReads = await meter.reads
        expect(automaticMeterReads == 0, "Opening quota must not refresh WorkBuddy accounts implicitly")
        expect(model.codexQuota.reading == nil, "Opening quota should not query Codex automatically")
        let initialKeys = await fixtures.queriedKeys
        expect(initialKeys.isEmpty, "Opening the panel must not call OpenCode without a key")
        await model.refreshQuotaForPopover()
        let codexReadsAfterPopover = await fixtures.codexReadCount
        let workBuddyReadsAfterPopover = await meter.reads
        expect(codexReadsAfterPopover == 0 && workBuddyReadsAfterPopover == 0,
               "Opening the status popover reads the Magpie source without querying folded legacy providers")
        expect(!model.automaticRefreshEnabled,
               "The user-triggered popover read does not change the saved background-refresh preference")
        let readsBeforeFreshPopover = await fixtures.codexReadCount
        let workBuddyReadsBeforeFreshPopover = await meter.reads
        await model.refreshQuotaForPopover()
        let codexReadsAfterFreshPopover = await fixtures.codexReadCount
        let workBuddyReadsAfterFreshPopover = await meter.reads
        expect(codexReadsAfterFreshPopover == readsBeforeFreshPopover
               && workBuddyReadsAfterFreshPopover == workBuddyReadsBeforeFreshPopover,
               "Opening again does not query unrelated providers")
        await model.refreshAllQuota()
        expect(await fixtures.codexReadCount == 0,
               "Bulk quota refresh no longer reads the legacy CLI Codex path")
        await model.refreshCodex()
        expect(model.codexQuota.reading?.collectedAt == now && model.codexQuota.reading?.isLocalRecord == false,
               "A successful Codex read should use its own fresh timestamp")
        expect(model.codexQuota.scopeIsConfirmed && model.codexQuota.reading?.accountID == "codex-fixture",
               "A successful reading keeps the official account scope in memory")
        var currentServerReading = model.codexQuota.reading
        expect(model.codexLocalHistory == history, "Local history must remain separately identifiable")
        expect(model.setRefreshIntervalMinutes(30) && model.setAutomaticRefreshEnabled(true),
               "Timed refresh preferences should be saved")
        let restored = AIToolsPanelModel(sources: AIToolsSources(
            codexQuota: { try await fixtures.codex() }, openCodeQuota: { await fixtures.openCode($0) }), openCodeKeys: keys,
            workBuddyAccounts: workBuddy, codexLocalReading: { history }, refreshSettings: refreshSettings,
            magpieSource: FixtureMagpieQuotaSource(), magpieCacheDefaults: isolatedDefaults(), now: { now })
        expect(restored.automaticRefreshEnabled && restored.refreshIntervalMinutes == 30,
               "Timed refresh preferences should survive model recreation")
        expect(model.setAutomaticRefreshEnabled(false) && restored.setAutomaticRefreshEnabled(false),
               "Timed refresh should be explicitly switchable off")

        let beforeConcurrentReads = await fixtures.codexReadCount
        await fixtures.holdNextCodexRead()
        let firstRefresh = Task { await model.refreshCodex() }
        await fixtures.waitForCodexRead()
        let duplicateRefresh = Task { await model.refreshCodex() }
        await fixtures.completeCodexRead()
        await firstRefresh.value
        await duplicateRefresh.value
        let afterConcurrentReads = await fixtures.codexReadCount
        expect(afterConcurrentReads == beforeConcurrentReads + 1,
               "Concurrent refresh requests should share one in-flight Codex request")

        expect(model.setAutomaticRefreshEnabled(true), "The scheduler should start from saved settings")
        let beforeScheduledRead = await fixtures.codexReadCount
        await model.automaticRefreshTick()
        expect(model.setAutomaticRefreshEnabled(false), "The scheduler should stop when disabled")
        await model.automaticRefreshTick()
        let afterScheduledRead = await fixtures.codexReadCount
        expect(afterScheduledRead == beforeScheduledRead,
               "The automatic scheduler does not restart legacy Codex RPC collection")
        await model.automaticRefreshTick()
        expect(await fixtures.codexReadCount == afterScheduledRead,
               "A tick after disabling automatic refresh must not issue another request")

        await fixtures.setCodexWindows([.init(label: "主要周期", remainingPercent: 0, resetsAt: now.addingTimeInterval(-1), windowDurationMinutes: 300)])
        await model.refreshCodex()
        expect(model.codexQuota.reading?.windows.first?.remainingPercent == 0
               && model.codexQuota.reading?.windows.first?.isExpired(at: now) == true,
               "A real zero remains distinct from unknown, and a past reset is marked expired")
        expect(model.codexQuota.reading?.windows.contains(where: { $0.windowDurationMinutes == 10_080 }) == true,
               "A partial same-account read retains the missing seven-day window")
        currentServerReading = model.codexQuota.reading
        await fixtures.setCodexIssue(.timedOut)
        await model.refreshCodex()
        expect(model.codexQuota.reading == currentServerReading && model.codexQuota.issue == .timedOut,
               "A timeout across a reset must preserve the old percentage and successful timestamp")
        expect(workBuddy.accounts.first?.quota?.credit?.remaining == 18, "Explicit refresh calls the existing meter")
        guard let workBuddyID = workBuddy.accounts.first?.id else { fatalError("missing fixture account") }
        let workBuddyBeforeLimit = workBuddy.accounts.first?.quota
        await meter.failNextQuota(until: now.addingTimeInterval(180))
        await workBuddy.refresh(workBuddyID)
        let readsAfterLimit = await meter.reads
        expect(workBuddy.accounts.first?.quota == workBuddyBeforeLimit
               && workBuddy.accounts.first?.quotaRetryAfter == now.addingTimeInterval(180)
               && workBuddy.issue(for: workBuddy.accounts[0]) == .rateLimited,
               "WorkBuddy rate limits retain their account snapshot and reset time")
        await workBuddy.refresh(workBuddyID)
        expect(await meter.reads == readsAfterLimit, "WorkBuddy refresh waits for the saved rate-limit reset")
        await fixtures.setCodexIssue(.needsAuthorization)
        await model.refreshCodex()
        expect(model.codexQuota.reading == currentServerReading && model.codexQuota.issue == .needsAuthorization,
               "Authorization failure must remain independent while retaining the old value")
        expect(!model.codexQuota.scopeIsConfirmed && model.codexLocalHistory == nil,
               "A failed read does not present old values as the current CLI account")
        await fixtures.setCodexIssue(.networkUnavailable)
        await model.refreshCodex()
        expect(model.codexQuota.issue == .networkUnavailable && model.codexQuota.cooldownUntil == nil
               && !model.codexQuota.scopeIsConfirmed,
               "a connection failure remains actionable, permits refresh, and does not claim the old account scope")
        let rateLimitExpiry = now.addingTimeInterval(120)
        let beforeRateLimit = await fixtures.codexReadCount
        await fixtures.setCodexIssue(.rateLimited(rateLimitExpiry))
        await model.refreshCodex()
        let afterRateLimit = await fixtures.codexReadCount
        expect(afterRateLimit == beforeRateLimit + 1 && model.codexQuota.cooldownUntil == rateLimitExpiry,
               "A rate limit should preserve its reset time")
        await fixtures.setCodexIssue(nil)
        await model.refreshCodex()
        expect(await fixtures.codexReadCount == afterRateLimit && model.codexQuota.reading == currentServerReading,
               "Repeated refreshes should respect the server cooldown and keep the old value")

        expect(!model.saveOpenCodeKey("invalid key"), "Keys with internal spaces must be rejected")
        expect(model.saveOpenCodeKey(" test-key "), "A user-provided key should be accepted")
        let pending = Task { await model.refreshOpenCode() }
        await fixtures.waitForOpenCodeRead()
        expect(model.saveOpenCodeKey("new-test-key"), "Replacing a key should succeed during refresh")
        await fixtures.completeOpenCodeRead()
        await pending.value
        expect(model.openCodeQuota.reading == nil && !model.openCodeQuota.isRefreshing,
               "A user-triggered read from the previous key must not replace the new key's quota")
        let current = Task { await model.refreshOpenCode() }
        await fixtures.waitForOpenCodeRead()
        await fixtures.completeOpenCodeRead()
        await current.value
        expect(model.openCodeQuota.reading?.windows == [FixtureSources.goWindow], "Current key should show the official Go value")
        expect(model.saveOpenCodeKey(nil) && model.openCodeQuota.reading == nil, "Removing the key also clears its quota")
        keys.failLoad = true
        await model.prepareQuotaPage()
        expect(model.openCodeKeyUnavailable && !model.hasOpenCodeKey,
               "An inaccessible saved OpenCode key must remain distinct from an unconfigured key")
        keys.failLoad = false
        model.checkOpenCodeKeyStatus()
        expect(!model.openCodeKeyUnavailable && !model.hasOpenCodeKey,
               "An accessible but absent OpenCode key should be shown as unconfigured")

        await model.refresh(.checkIn)
        let finalKeys = await fixtures.queriedKeys
        expect(finalKeys == ["test-key", "new-test-key"], "Only approved Go key reads should reach the synthetic transport")

        let parallelKeys = MemoryGoKeys()
        parallelKeys.key = "parallel-key"
        let parallelModel = AIToolsPanelModel(
            sources: AIToolsSources(codexQuota: { try await fixtures.codex() },
                                    openCodeQuota: { await fixtures.openCode($0) }),
            openCodeKeys: parallelKeys, workBuddyAccounts: workBuddy, codexLocalReading: { history },
            magpieSource: FixtureMagpieQuotaSource(), magpieCacheDefaults: isolatedDefaults(), now: { now }
        )
        let priorQueryCount = await fixtures.queryCount()
        let codexReadsBeforePopover = await fixtures.codexReadCount
        await parallelModel.refreshQuotaForPopover()
        let queryCountAfterPopover = await fixtures.queryCount()
        let codexReadsAfterStatusPopover = await fixtures.codexReadCount
        expect(queryCountAfterPopover == priorQueryCount
               && codexReadsAfterStatusPopover == codexReadsBeforePopover
               && parallelModel.codexQuota.reading == nil && parallelModel.openCodeQuota.reading == nil,
               "The status popover does not query collapsed OpenCode or legacy Codex providers")

        var scopeNow = now
        let scopedSources = FixtureSources()
        let scopedModel = AIToolsPanelModel(
            sources: AIToolsSources(codexQuota: { try await scopedSources.codex() },
                                    openCodeQuota: { await scopedSources.openCode($0) }),
            openCodeKeys: MemoryGoKeys(), workBuddyAccounts: workBuddy,
            codexLocalReading: { history }, refreshSettings: MemoryRefreshSettings(),
            magpieSource: FixtureMagpieQuotaSource(), magpieCacheDefaults: isolatedDefaults(), now: { scopeNow }
        )
        await scopedModel.refreshCodex()
        let firstScopedReading = scopedModel.codexQuota.reading
        scopeNow = scopeNow.addingTimeInterval(60)
        await scopedSources.setCodexWindows([
            .init(label: "primary", remainingPercent: 22, resetsAt: now.addingTimeInterval(3_600), windowDurationMinutes: 300)
        ])
        await scopedModel.refreshCodex()
        let mergedScopedReading = scopedModel.codexQuota.reading
        expect(mergedScopedReading?.windows.count == 2
              && mergedScopedReading?.windows.first(where: { $0.windowDurationMinutes == 10_080 })?.observedAt
                == firstScopedReading?.windows.first(where: { $0.windowDurationMinutes == 10_080 })?.observedAt
              && mergedScopedReading?.windows.first(where: { $0.windowDurationMinutes == 300 })?.observedAt == scopeNow,
              "same-account partial reads preserve the missing window's original time and refresh only returned windows")
        expect(scopedModel.codexLocalHistory == history,
              "a legacy local snapshot is usable only when its recorded account scope matches the current CLI account")

        let beforeEmptyRead = scopedModel.codexQuota.reading
        await scopedSources.setCodexWindows([])
        await scopedModel.refreshCodex()
        expect(scopedModel.codexQuota.scopeIsConfirmed && scopedModel.codexQuota.issue == .unsupported
              && scopedModel.codexQuota.reading == beforeEmptyRead,
              "an empty response with the same explicit account keeps the last same-account history and its timestamps")

        await scopedSources.setCodexAccountID("different-codex-account")
        await scopedSources.setCodexWindows([
            .init(label: "primary", remainingPercent: 51, resetsAt: now.addingTimeInterval(3_600), windowDurationMinutes: 300)
        ])
        await scopedModel.refreshCodex()
        expect(scopedModel.codexQuota.reading?.accountID == "different-codex-account"
              && scopedModel.codexQuota.reading?.windows.count == 1
              && scopedModel.codexLocalHistory == nil,
              "a changed account scope does not merge the previous account or unattributed local snapshot")

        await scopedSources.setCodexAccountID(nil)
        await scopedSources.setCodexWindows([
            .init(label: "secondary", remainingPercent: 14, resetsAt: now.addingTimeInterval(86_400), windowDurationMinutes: 10_080)
        ])
        await scopedModel.refreshCodex()
        expect(scopedModel.codexQuota.reading?.accountID == nil && scopedModel.codexQuota.reading?.windows.count == 1,
              "a successful no-ID response is displayed alone and does not reuse a previous account's missing window")
        await scopedSources.setCodexWindows([])
        await scopedModel.refreshCodex()
        expect(!scopedModel.codexQuota.scopeIsConfirmed,
              "an empty no-ID response cannot keep previous readings presented as the current account")

        print("PASS: quota source and freshness, saved WorkBuddy refresh, Go key isolation, check-in isolation and model-check navigation")

        let racingAccount = WorkBuddyAccount(
            id: .init(product: .domestic, uid: "loading-fixture", enterpriseID: nil), name: "Synthetic loading fixture",
            credential: .init(accessToken: "synthetic", refreshToken: nil, expiresAt: nil,
                              refreshExpiresAt: nil, domain: "fixture")
        )
        let heldVault = HeldFixtureVault(account: racingAccount)
        let racingMeter = FixtureMeter()
        let racingAccounts = WorkBuddyQuotaAccounts(vault: heldVault, service: racingMeter, now: { now })
        let racingSources = FixtureSources()
        let racingModel = AIToolsPanelModel(
            sources: AIToolsSources(codexQuota: { try await racingSources.codex() },
                                    openCodeQuota: { await racingSources.openCode($0) }),
            openCodeKeys: MemoryGoKeys(), workBuddyAccounts: racingAccounts,
            codexLocalReading: { nil }, refreshSettings: MemoryRefreshSettings(),
            magpieSource: FixtureMagpieQuotaSource(), magpieCacheDefaults: isolatedDefaults(), now: { now }
        )
        let opening = Task { await racingModel.prepareQuotaPage() }
        await heldVault.waitForLoad()
        let immediateBulk = Task { await racingModel.refreshAllQuota() }
        try? await Task.sleep(for: .milliseconds(20))
        expect(await racingMeter.reads == 0,
               "Immediate full refresh must wait for the same in-flight WorkBuddy account load")
        await heldVault.completeLoad()
        await opening.value
        await immediateBulk.value
        let sharedLoadCount = await heldVault.loadCount
        let postLoadMeterReads = await racingMeter.reads
        expect(sharedLoadCount == 1 && postLoadMeterReads == 1,
               "Opening and immediate full refresh should share one account load and refresh its account")
    }

    @MainActor
    private static func verifyMagpieQuotaPath() async {
        let payload = #"{"data":[{"provider":"codex","user":"fixture+a@example.test","readAt":"2026-12-28T00:01:00Z","windows":[{"name":"7 days","used":0,"resetsAt":"2027-01-04T00:01:00Z"},{"name":"5 hours","used":100,"resetsAt":"2026-12-28T05:01:00Z"}]},{"provider":"codex","user":"fixture+b@example.test","readAt":"2026-12-28T00:02:00Z","windows":[{"name":"7 days","used":40,"resetsAt":"2027-01-04T00:02:00Z"}]},{"provider":"other","user":"ignored@example.test","readAt":"2026-12-28T00:02:00Z","windows":[]}] }"#
        let parsed = try! MagpieCodexQuotaParser.parse(Data(payload.utf8))
        expect(parsed.count == 2 && parsed[0].stableKey != parsed[1].stableKey,
               "Magpie parser retains two distinct Codex users regardless of response order")
        expect(Set(parsed.map(\.displayName)).count == 2 && parsed.allSatisfy { !$0.displayName.contains("@") },
               "Masked account aliases stay distinguishable without showing user names")
        let fixtureA = parsed.first { $0.user == "fixture+a@example.test" }!
        let fixtureA5h = fixtureA.windows.first { $0.durationMinutes == 300 }
        let fixtureA7d = fixtureA.windows.first { $0.durationMinutes == 10_080 }
        expect(fixtureA5h?.remainingPercent == 0 && fixtureA7d?.remainingPercent == 100,
               "used is converted to remaining and a real zero remains explicit")
        expect(fixtureA.windows.map(\.durationMinutes) == [300, 10_080]
               && fixtureA5h?.resetsAt != nil && fixtureA7d?.resetsAt != nil,
               "window names map to 5-hour and 7-day durations with their own reset times")
        expect(parsed.first { $0.user == "fixture+b@example.test" }?.windows.count == 1,
               "A partial response keeps the absent window missing rather than borrowing another account")
        expect(MagpieCodexQuotaParser.stableKey(user: "CaseFixture@example.test")
               == MagpieCodexQuotaParser.stableKey(user: "casefixture@example.test"),
               "Case variants match Magpie's case-insensitive account refresh identity")
        let malformed = #"{"data":[{"provider":"codex","user":"fixture-malformed@example.test","readAt":"2099-01-01T00:00:00Z","error":"private upstream diagnostic","windows":[{"name":"5 hours","used":true,"resetsAt":"2099-01-01T01:00:00Z"},{"name":"5 hours","used":50,"resetsAt":"2099-01-01T01:00:00Z"}]}]}"#
        let malformedAccount = try! MagpieCodexQuotaParser.parse(Data(malformed.utf8)).first!
        expect(malformedAccount.windows.isEmpty && malformedAccount.readAt == nil
               && malformedAccount.issue == "读取未完成",
               "Booleans, absurd future timestamps and upstream diagnostics cannot become quota values")
        let validReadAt = ISO8601DateFormatter().string(from: Date())
        let booleanUsed = #"{"data":[{"provider":"codex","user":"fixture-bool@example.test","readAt":"\#(validReadAt)","windows":[{"name":"5 hours","used":true,"resetsAt":"2027-01-01T00:00:00Z"}]}]}"#
        expect(try! MagpieCodexQuotaParser.parse(Data(booleanUsed.utf8)).first?.windows.isEmpty == true,
               "JSON booleans are not bridged into numeric percentages")
        let duplicateWindows = #"{"data":[{"provider":"codex","user":"fixture-duplicate@example.test","readAt":"\#(validReadAt)","windows":[{"name":"5 hours","used":20,"resetsAt":"2027-01-01T00:00:00Z"},{"name":"5 hours","used":30,"resetsAt":"2027-01-01T00:00:00Z"}]}]}"#
        expect(try! MagpieCodexQuotaParser.parse(Data(duplicateWindows.utf8)).first?.windows.isEmpty == true,
               "Ambiguous duplicate window names at the same timestamp are rejected")
        let plainBody = "{\"ok\":1}"
        let plainResponse = Data("HTTP/1.1 200 OK\r\nContent-Length: \(plainBody.utf8.count)\r\n\r\n\(plainBody)".utf8)
        let chunkedResponse = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n8\r\n\(plainBody)\r\n0\r\n\r\n".utf8)
        expect((try? MagpieCodexQuotaClient.parseHTTPResponse(plainResponse) == Data(plainBody.utf8)) == true,
               "The loopback response parser accepts a bounded Content-Length body")
        expect((try? MagpieCodexQuotaClient.parseHTTPResponse(chunkedResponse) == Data(plainBody.utf8)) == true,
               "The loopback response parser decodes a chunked JSON body")
        let redirect = Data("HTTP/1.1 302 Found\r\nLocation: http://example.invalid/?user=private-marker\r\nContent-Length: 0\r\n\r\n".utf8)
        do {
            _ = try MagpieCodexQuotaClient.parseHTTPResponse(redirect)
            expect(false, "Redirect responses must be rejected without following their target")
        } catch {
            expect(error as? AIToolReadError == .networkUnavailable
                   && !String(describing: error).contains("private-marker"),
                   "Rejected redirects expose only a generic error and do not follow or echo the target")
        }

        let transport = MagpieTransportFixture()
        let client = MagpieCodexQuotaClient(transport: { method, path in
            try await transport.respond(method: method, path: path)
        })
        let cached = try! await client.cachedCards()
        let selected = cached.first { $0.user == "fixture+account@example.test" }!
        await transport.setHoldRefresh(true)
        let firstRefresh = Task { await client.refreshAccounts([selected]) }
        await transport.waitForRefresh()
        let duplicateRefresh = Task { await client.refreshAccounts([selected]) }
        await transport.releaseRefresh()
        let firstResult = await firstRefresh.value
        let duplicateResult = await duplicateRefresh.value
        let counts = await (transport.postCount, transport.capturedTargetIsEncoded)
        expect(counts.0 == 1 && counts.1,
               "Concurrent refreshes share one targeted request and encode the user safely")
        expect(firstResult.readings.count == 1 && duplicateResult.readings.count == 1
               && firstResult.readings[0].stableKey == selected.stableKey
               && firstResult.readings[0].windows.first(where: { $0.durationMinutes == 300 })?.remainingPercent == 60,
               "A reordered full-list refresh response merges only the requested account")

        await transport.setFailSecondAccount(true)
        let second = cached.first { $0.user == "fixture-second@example.test" }!
        let partial = await client.refreshAccounts([selected, second])
        expect(partial.readings.contains(where: { $0.stableKey == selected.stableKey })
               && partial.failedKeys == [second.stableKey],
               "A single-account refresh failure leaves the other account result available")

        let store = isolatedDefaults()
        let now = Date()
        let freshA = MagpieCodexAccount(
            stableKey: MagpieCodexQuotaParser.stableKey(user: "fixture-cache-a"),
            displayName: "Codex 账号 · A001", user: "fixture-cache-a",
            windows: [
                .init(durationMinutes: 300, remainingPercent: 0, resetsAt: now.addingTimeInterval(3600), observedAt: now),
                .init(durationMinutes: 10_080, remainingPercent: 68, resetsAt: now.addingTimeInterval(86_400), observedAt: now),
            ], readAt: now, issue: nil
        )
        let freshB = MagpieCodexAccount(
            stableKey: MagpieCodexQuotaParser.stableKey(user: "fixture-cache-b"),
            displayName: "Codex 账号 · B002", user: "fixture-cache-b",
            windows: [
                .init(durationMinutes: 300, remainingPercent: 45, resetsAt: now.addingTimeInterval(3600), observedAt: now),
                .init(durationMinutes: 10_080, remainingPercent: 21, resetsAt: now.addingTimeInterval(86_400), observedAt: now),
            ], readAt: now, issue: nil
        )
        let magpieSource = FixtureMagpieQuotaSource(cards: [freshB, freshA])
        let account = WorkBuddyAccount(
            id: .init(product: .domestic, uid: "magpie-model-fixture", enterpriseID: nil), name: "fixture",
            credential: .init(accessToken: "synthetic", refreshToken: nil, expiresAt: nil,
                              refreshExpiresAt: nil, domain: "fixture")
        )
        let workBuddy = WorkBuddyQuotaAccounts(vault: FixtureVault(account: account), service: FixtureMeter())
        let keys = MemoryGoKeys()
        let source = AIToolsSources(codexQuota: { throw AIToolReadError.unavailable }, openCodeQuota: { _ in [] })
        let model = AIToolsPanelModel(sources: source, openCodeKeys: keys, workBuddyAccounts: workBuddy,
                                      codexLocalReading: { nil }, magpieSource: magpieSource,
                                      magpieCacheDefaults: store)
        await model.refreshMagpieCache()
        expect(model.magpieAccounts.count == 2 && model.magpieAccounts.first?.windows.count == 2,
               "The dashboard merges unordered accounts and both windows independently")
        model.selectMagpieAccount(freshB.stableKey)
        let savedData = store.data(forKey: "magpie.codex.quotaHistory.v1")
        expect(savedData.flatMap { String(data: $0, encoding: .utf8) }?.contains("fixture-cache-b") == false,
               "Persistent history stores only stable hashed keys, not source account identifiers")

        let oneWindowA = MagpieCodexAccount(
            stableKey: freshA.stableKey, displayName: freshA.displayName, user: freshA.user,
            windows: [.init(durationMinutes: 300, remainingPercent: 12, resetsAt: now.addingTimeInterval(3600),
                            observedAt: now.addingTimeInterval(1))], readAt: now.addingTimeInterval(1), issue: nil
        )
        await magpieSource.replaceCards([freshB, oneWindowA], failures: [freshB.stableKey])
        await model.refreshMagpieAccount(freshB.stableKey)
        let failedB = model.magpieAccounts.first { $0.stableKey == freshB.stableKey }
        expect(failedB?.windows.count == 2 && failedB?.issue != nil,
               "A failed account refresh preserves its own history and exposes a generic issue")
        await model.refreshMagpieCache()
        let retainedA = model.magpieAccounts.first { $0.stableKey == freshA.stableKey }
        let retainedB = model.magpieAccounts.first { $0.stableKey == freshB.stableKey }
        expect(retainedA?.windows.first(where: { $0.durationMinutes == 300 })?.remainingPercent == 12
               && retainedA?.windows.first(where: { $0.durationMinutes == 10_080 })?.remainingPercent == 68,
               "Partial newer responses update one window and preserve the other with its original timestamp")
        expect(retainedB?.windows.count == 2,
               "A later cache read still cannot erase the failed account's history")

        let restored = AIToolsPanelModel(sources: source, openCodeKeys: keys, workBuddyAccounts: workBuddy,
                                         codexLocalReading: { nil }, magpieSource: FixtureMagpieQuotaSource(),
                                         magpieCacheDefaults: store)
        expect(restored.selectedMagpieAccount?.stableKey == freshB.stableKey
               && restored.magpieAccounts.count == 2
               && restored.magpieAccounts.allSatisfy { $0.user == nil },
               "Selected account and window history persist without persisting live user identifiers")

        print("PASS: Magpie parser, paired windows, targeted refresh, partial failures, zero value and selection history")
    }
}
