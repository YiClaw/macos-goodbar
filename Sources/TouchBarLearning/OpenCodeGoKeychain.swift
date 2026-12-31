import Foundation
import LocalAuthentication
import Security

struct OpenCodeGoKeychain: OpenCodeGoKeyStore {
    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.yihuirui.goodbar.opencode-go",
            kSecAttrAccount as String: "user-provided-key"
        ]
    }

    func load() throws -> String? {
        var request = item
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw AIToolReadError.failed
        }
        return key
    }

    func save(_ key: String?) throws {
        guard let key else {
            let status = SecItemDelete(item as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AIToolReadError.failed }
            return
        }
        let changes = [kSecValueData as String: Data(key.utf8)]
        let update = SecItemUpdate(item as CFDictionary, changes as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AIToolReadError.failed }

        var addition = item
        addition[kSecValueData as String] = changes[kSecValueData as String]
        let status = SecItemAdd(addition as CFDictionary, nil)
        if status == errSecDuplicateItem,
           SecItemUpdate(item as CFDictionary, changes as CFDictionary) == errSecSuccess { return }
        guard status == errSecSuccess else { throw AIToolReadError.failed }
    }
}
