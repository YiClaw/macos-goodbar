import Combine
import Foundation

enum WorkBuddyProduct: String, CaseIterable, Codable, Sendable {
    case domestic = "workbuddy"
    case international = "workbuddy-ai"

    var title: String {
        switch self {
        case .domestic: return "WorkBuddy 国内版"
        case .international: return "WorkBuddy AI 国际版"
        }
    }
}

struct WorkBuddyAccountID: Hashable, Codable, Sendable {
    let product: WorkBuddyProduct
    let uid: String
    let enterpriseID: String?

    var storageKey: String {
        // Encode components separately so even a UID containing punctuation cannot alias another account.
        let user = Data(uid.utf8).base64EncodedString()
        let enterprise = enterpriseID.map { Data($0.utf8).base64EncodedString() } ?? ""
        return "\(product.rawValue):\(user):\(enterprise)"
    }
}

struct WorkBuddyCredential: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let refreshExpiresAt: Date?
    var domain: String
}

struct WorkBuddyCredit: Codable, Equatable, Sendable {
    let remaining: Double?
    let limit: Double?
    let used: Double?
}

struct WorkBuddyQuota: Codable, Equatable, Sendable {
    let credit: WorkBuddyCredit?
    let prepaid: Double?
    let unlimited: Bool
    let resetsAt: Date?
    let creditsExpireAt: Date?
    let updatedAt: Date
}

enum WorkBuddyQuotaIssue: String, Error, Codable, Sendable {
    case needsAuthorization, awaitingRefresh, network, upstream, invalidResponse, noQuota, storage, busy, rateLimited
    case authorizationTimeout, browserUnavailable, wrongAccount, wrongProduct, alreadyAdded

    var message: String {
        switch self {
        case .needsAuthorization: return "未登录，请重新授权"
        case .awaitingRefresh: return "重新授权后尚未获取新额度"
        case .network: return "连接失败，请重试"
        case .upstream: return "服务暂时无法返回数据，请重试"
        case .invalidResponse: return "无法识别服务返回的数据"
        case .noQuota: return "服务未提供额度"
        case .storage: return "无法读写 GoodBar 钥匙串记录，请检查访问权限后重试"
        case .busy: return "另一 GoodBar 实例正在使用额度账号记录"
        case .rateLimited: return "服务限流"
        case .authorizationTimeout: return "浏览器授权已超时，请重试"
        case .browserUnavailable: return "无法打开官方授权页面"
        case .wrongAccount: return "浏览器授权的账号与所选账号不同"
        case .wrongProduct: return "服务返回的账号与所选产品不同"
        case .alreadyAdded: return "该账号已添加，请从该行重新授权"
        }
    }
}

struct WorkBuddyAccount: Codable, Sendable {
    let id: WorkBuddyAccountID
    let name: String
    var credential: WorkBuddyCredential
    var quota: WorkBuddyQuota? = nil
    var issue: WorkBuddyQuotaIssue? = nil
    var quotaRetryAfter: Date? = nil
}

struct WorkBuddyQuotaRateLimit: Error, Sendable {
    let retryAt: Date
}

struct WorkBuddyAccountList: Sendable {
    let accounts: [WorkBuddyAccount]
    let unreadableCount: Int
}

protocol WorkBuddyQuotaVault: Sendable {
    func load(allowInteraction: Bool) async throws -> WorkBuddyAccountList
    func insert(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws
    func update(_ account: WorkBuddyAccount, allowInteraction: Bool) async throws
    func remove(_ id: WorkBuddyAccountID, allowInteraction: Bool) async throws
}

extension WorkBuddyQuotaVault {
    func insert(_ account: WorkBuddyAccount) async throws { try await insert(account, allowInteraction: false) }
    func update(_ account: WorkBuddyAccount) async throws { try await update(account, allowInteraction: false) }
    func remove(_ id: WorkBuddyAccountID) async throws { try await remove(id, allowInteraction: false) }
}

protocol WorkBuddyQuotaService: Sendable {
    func authorize(_ product: WorkBuddyProduct, openBrowser: @MainActor (URL) -> Bool) async throws -> WorkBuddyAccount
    func renew(_ account: WorkBuddyAccount) async throws -> WorkBuddyCredential
    func quota(for account: WorkBuddyAccount) async throws -> WorkBuddyQuota
}

private actor WorkBuddyQuotaRefreshLimiter {
    private let maximumConcurrent: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maximumConcurrent: Int) { self.maximumConcurrent = max(1, maximumConcurrent) }

    func acquire() async {
        if active < maximumConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            active -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
final class WorkBuddyQuotaAccounts: ObservableObject {
    private let vault: any WorkBuddyQuotaVault
    private let service: any WorkBuddyQuotaService
    private let now: () -> Date
    private let refreshLimiter = WorkBuddyQuotaRefreshLimiter(maximumConcurrent: 4)
    private var records: [WorkBuddyAccountID: WorkBuddyAccount] = [:]
    private var unsaved: Set<WorkBuddyAccountID> = []
    private var loadTask: Task<Void, Never>?
    private var fullRefreshTask: Task<Void, Never>?
    private(set) var refreshing: Set<WorkBuddyAccountID> = []
    private(set) var changing: Set<WorkBuddyAccountID> = []
    private(set) var isAuthorizing = false
    private(set) var isRefreshingAll = false
    private(set) var isLoading = false
    @Published private(set) var isLoaded = false
    private(set) var unreadableCount = 0
    private(set) var notice: String?
    private var changeObservers: [UUID: () -> Void] = [:]
    private var activeBulkRefreshes = 0

    @discardableResult
    func addChangeObserver(_ observer: @escaping () -> Void) -> UUID {
        let identifier = UUID()
        changeObservers[identifier] = observer
        return identifier
    }

    func removeChangeObserver(_ identifier: UUID) {
        changeObservers.removeValue(forKey: identifier)
    }

    private func notifyChange() {
        objectWillChange.send()
        for observer in changeObservers.values { observer() }
    }

    init(vault: any WorkBuddyQuotaVault, service: any WorkBuddyQuotaService, now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.service = service
        self.now = now
    }

    var accounts: [WorkBuddyAccount] {
        records.values.sorted { first, second in
            let order = first.name.localizedStandardCompare(second.name)
            if order == .orderedSame { return first.id.storageKey < second.id.storageKey }
            return order == .orderedAscending
        }
    }

    func issue(for account: WorkBuddyAccount) -> WorkBuddyQuotaIssue? {
        if unsaved.contains(account.id) { return .storage }
        if account.issue == .needsAuthorization { return .needsAuthorization }
        if account.issue == .rateLimited, account.quotaRetryAfter.map({ $0 > now() }) == true { return .rateLimited }
        let credential = account.credential
        let expired = credential.expiresAt.map { $0 <= now() } == true
        let cannotRenew = credential.refreshToken == nil || credential.refreshExpiresAt.map { $0 <= now() } == true
        return expired && cannotRenew ? .needsAuthorization : account.issue
    }

    func isQuotaStale(_ account: WorkBuddyAccount) -> Bool {
        guard let quota = account.quota else { return false }
        return quota.resetsAt.map { $0 <= now() } == true
            || quota.creditsExpireAt.map { $0 <= now() } == true
    }

    func load() async { await load(allowInteraction: false, force: false) }

    /// Explicit account management can retry a quiet read with normal Keychain
    /// authorization after a signature or access-control change.
    func reloadWithUserInteraction() async {
        guard !isLoading, !isAuthorizing, !isRefreshingAll, refreshing.isEmpty, changing.isEmpty else { return }
        await load(allowInteraction: true, force: true)
    }

    private func load(allowInteraction: Bool, force: Bool) async {
        if let task = loadTask {
            await task.value
            if !force || !isLoaded { return }
            // A manual reload that raced startup retries after its quiet read.
        }
        if let task = loadTask { await task.value; return }
        if isLoaded && !force { return }

        isLoading = true
        notice = nil
        notifyChange()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isLoading = false
                self.loadTask = nil
                self.notifyChange()
            }
            do {
                let loaded = try await self.vault.load(allowInteraction: allowInteraction)
                for account in loaded.accounts { self.records[account.id] = account }
                self.unreadableCount = loaded.unreadableCount
                self.isLoaded = true
            } catch {
                self.notice = (error as? WorkBuddyQuotaIssue ?? .storage).message
            }
        }
        loadTask = task
        await task.value
    }

    func authorize(_ product: WorkBuddyProduct, replacing id: WorkBuddyAccountID? = nil,
                   openBrowser: @MainActor (URL) -> Bool) async {
        guard isLoaded, !isLoading, !isAuthorizing else { return }
        if let id {
            guard id.product == product, records[id] != nil, !changing.contains(id), !refreshing.contains(id) else { return }
            changing.insert(id)
        }
        isAuthorizing = true
        notice = "请在浏览器中为 GoodBar 选择要授权的\(product.title)账号。"
        notifyChange()
        var savedID: WorkBuddyAccountID?
        do {
            var account = try await service.authorize(product, openBrowser: openBrowser)
            try Task.checkCancellation()
            guard account.id.product == product else { throw WorkBuddyQuotaIssue.wrongProduct }
            if let id {
                guard account.id == id else { throw WorkBuddyQuotaIssue.wrongAccount }
                account.quota = records[id]?.quota
                account.quotaRetryAfter = nil
                if account.quota != nil { account.issue = .awaitingRefresh }
                try await vault.update(account, allowInteraction: true)
            } else {
                guard records[account.id] == nil else { throw WorkBuddyQuotaIssue.alreadyAdded }
                try await vault.insert(account, allowInteraction: true)
            }
            records[account.id] = account
            unsaved.remove(account.id)
            savedID = account.id
            notice = nil
        } catch is CancellationError {
            notice = "已取消浏览器授权"
        } catch {
            notice = (error as? WorkBuddyQuotaIssue ?? .storage).message
        }
        isAuthorizing = false
        if let id { changing.remove(id) }
        notifyChange()
        if let savedID { await refresh(savedID) }
    }

    func remove(_ id: WorkBuddyAccountID) async {
        guard !isLoading, records[id] != nil, !refreshing.contains(id), !changing.contains(id) else { return }
        changing.insert(id)
        notifyChange()
        defer { changing.remove(id); notifyChange() }
        do {
            try await vault.remove(id, allowInteraction: true)
            records.removeValue(forKey: id)
            unsaved.remove(id)
            if !isAuthorizing { notice = nil }
        } catch {
            if !isAuthorizing { notice = WorkBuddyQuotaIssue.storage.message }
        }
    }

    func canRefresh(_ account: WorkBuddyAccount) -> Bool {
        !isLoading && !refreshing.contains(account.id) && !changing.contains(account.id)
            && issue(for: account) != .needsAuthorization
            && account.quotaRetryAfter.map { $0 > now() } != true
    }

    func refresh(_ id: WorkBuddyAccountID) async {
        guard let account = records[id], canRefresh(account) else { return }
        refreshing.insert(id)
        notifyChange()
        await runLimitedRefresh(id)
    }

    func refreshAll() async {
        if let existing = fullRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshAccounts(self.accounts.filter(self.canRefresh).map(\.id))
        }
        fullRefreshTask = task
        await task.value
        fullRefreshTask = nil
    }

    /// Refreshes only accounts with no quota, expired quota, or an old saved
    /// snapshot. This is used for a user opening the status popover; it does
    /// not change the separately persisted background-refresh preference.
    func refreshMissingOrStale(olderThan interval: TimeInterval) async {
        await load()
        let cutoff = max(0, interval)
        let ids = accounts.filter { account in
            account.quota == nil
                || isQuotaStale(account)
                || now().timeIntervalSince(account.quota?.updatedAt ?? .distantPast) >= cutoff
        }.map(\.id)
        await refreshAccounts(ids)
    }

    private func refreshAccounts(_ ids: [WorkBuddyAccountID]) async {
        guard !isLoading else { return }
        let ids = ids.filter { id in
            guard let account = records[id] else { return false }
            return canRefresh(account)
        }
        guard !ids.isEmpty else { return }
        activeBulkRefreshes += 1
        isRefreshingAll = true
        refreshing.formUnion(ids)
        notifyChange()
        defer {
            activeBulkRefreshes -= 1
            isRefreshingAll = activeBulkRefreshes > 0
            notifyChange()
        }
        await withTaskGroup(of: Void.self) { group in
            var remaining = ids.dropFirst(4).makeIterator()
            for id in ids.prefix(4) { group.addTask { await self.runLimitedRefresh(id) } }
            while await group.next() != nil {
                if let id = remaining.next() { group.addTask { await self.runLimitedRefresh(id) } }
            }
        }
    }

    private func runLimitedRefresh(_ id: WorkBuddyAccountID) async {
        await refreshLimiter.acquire()
        await runRefresh(id)
        await refreshLimiter.release()
    }

    private func save(_ account: WorkBuddyAccount) async throws {
        records[account.id] = account
        do {
            try await vault.update(account)
            unsaved.remove(account.id)
        } catch {
            unsaved.insert(account.id)
            throw WorkBuddyQuotaIssue.storage
        }
    }

    private func runRefresh(_ id: WorkBuddyAccountID) async {
        defer { refreshing.remove(id); notifyChange() }
        guard var account = records[id] else { return }
        do {
            // If saving a rotated credential failed, retry that save before making another request.
            if unsaved.contains(id) { try await save(account) }
            if issue(for: account) == .needsAuthorization { return }
            let expired = account.credential.expiresAt.map { $0 <= now() } == true
            if expired {
                account.credential = try await service.renew(account)
                try await save(account)
            }
            do {
                account.quota = try await service.quota(for: account)
            } catch WorkBuddyQuotaIssue.needsAuthorization where !expired {
                account.credential = try await service.renew(account)
                try await save(account)
                account.quota = try await service.quota(for: account)
            }
            account.issue = nil
            account.quotaRetryAfter = nil
        } catch let rateLimit as WorkBuddyQuotaRateLimit {
            account.issue = .rateLimited
            account.quotaRetryAfter = rateLimit.retryAt
        } catch WorkBuddyQuotaIssue.storage {
            return
        } catch is CancellationError {
            return
        } catch {
            account.issue = error as? WorkBuddyQuotaIssue ?? .network
        }
        try? await save(account) // Failed writes stay visible through issue(for:).
    }
}
