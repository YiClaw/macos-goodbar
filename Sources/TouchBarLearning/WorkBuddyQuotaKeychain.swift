import Darwin
import Foundation
import LocalAuthentication
import Security

/// Holds the local roster lease for the lifetime of a GoodBar instance's quota window.
/// A second copy cannot rotate a token from the same Keychain item concurrently.
final class WorkBuddyQuotaLease {
    private let descriptor: Int32

    init(url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw WorkBuddyQuotaIssue.storage
        }
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw WorkBuddyQuotaIssue.storage }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            close(fd)
            throw WorkBuddyQuotaIssue.storage
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let lockError = errno
            close(fd)
            throw lockError == EWOULDBLOCK ? WorkBuddyQuotaIssue.busy : .storage
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

actor WorkBuddyQuotaKeychain: WorkBuddyQuotaVault {
    private let service = "io.github.yihuirui.goodbar.workbuddy-quota.accounts.v1"
    private var lease: WorkBuddyQuotaLease?

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    private func query(for key: String) -> [String: Any] {
        query.merging([kSecAttrAccount as String: key]) { _, value in value }
    }

    private func authenticationContext(allowInteraction: Bool) -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = !allowInteraction
        return context
    }

    func load(allowInteraction: Bool) throws -> WorkBuddyAccountList {
        if lease == nil {
            guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw WorkBuddyQuotaIssue.storage
            }
            lease = try WorkBuddyQuotaLease(url: support.appendingPathComponent("GoodBar/.workbuddy-quota.lock"))
        }
        var listing = query
        listing[kSecMatchLimit as String] = kSecMatchLimitAll
        listing[kSecReturnAttributes as String] = true
        listing[kSecUseAuthenticationContext as String] = authenticationContext(allowInteraction: allowInteraction)
        var result: CFTypeRef?
        let status = SecItemCopyMatching(listing as CFDictionary, &result)
        if status == errSecItemNotFound { return WorkBuddyAccountList(accounts: [], unreadableCount: 0) }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw WorkBuddyQuotaIssue.storage
        }
        var accounts: [WorkBuddyAccount] = []
        for item in items {
            if let key = item[kSecAttrAccount as String] as? String,
               let account = read(key, allowInteraction: allowInteraction) {
                accounts.append(account)
            }
        }
        return WorkBuddyAccountList(accounts: accounts, unreadableCount: items.count - accounts.count)
    }

    private func read(_ key: String, allowInteraction: Bool) -> WorkBuddyAccount? {
        var request = query(for: key)
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        request[kSecUseAuthenticationContext as String] = authenticationContext(allowInteraction: allowInteraction)
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let account = try? JSONDecoder().decode(WorkBuddyAccount.self, from: data),
              account.id.storageKey == key else { return nil }
        return account
    }

    func insert(_ account: WorkBuddyAccount, allowInteraction: Bool) throws {
        guard lease != nil else { throw WorkBuddyQuotaIssue.storage }
        var item = query(for: account.id.storageKey)
        item[kSecAttrLabel as String] = "GoodBar · \(account.id.product.title)"
        item[kSecValueData as String] = try JSONEncoder().encode(account)
        item[kSecUseAuthenticationContext as String] = authenticationContext(allowInteraction: allowInteraction)
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { throw WorkBuddyQuotaIssue.alreadyAdded }
        guard status == errSecSuccess else { throw WorkBuddyQuotaIssue.storage }
    }

    func update(_ account: WorkBuddyAccount, allowInteraction: Bool) throws {
        guard lease != nil else { throw WorkBuddyQuotaIssue.storage }
        let attributes = [kSecValueData as String: try JSONEncoder().encode(account)]
        var item = query(for: account.id.storageKey)
        item[kSecUseAuthenticationContext as String] = authenticationContext(allowInteraction: allowInteraction)
        guard SecItemUpdate(item as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
            throw WorkBuddyQuotaIssue.storage
        }
    }

    func remove(_ id: WorkBuddyAccountID, allowInteraction: Bool) throws {
        guard lease != nil else { throw WorkBuddyQuotaIssue.storage }
        var item = query(for: id.storageKey)
        item[kSecUseAuthenticationContext as String] = authenticationContext(allowInteraction: allowInteraction)
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WorkBuddyQuotaIssue.storage }
    }
}
