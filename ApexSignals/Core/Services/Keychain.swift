import Foundation
#if canImport(Security)
import Security
#endif

/// Cross-platform secret storage abstraction for dependency injection and deterministic testing.
protocol SecretStore: Sendable {
    @discardableResult func set(_ value: String, for account: String) -> Bool
    func get(_ account: String) -> String?
    func delete(_ account: String)
    func has(_ account: String) -> Bool
}

struct KeychainSecretStore: SecretStore {
    init() {}

    @discardableResult
    func set(_ value: String, for account: String) -> Bool {
        Keychain.set(value, for: account)
    }

    func get(_ account: String) -> String? {
        Keychain.get(account)
    }

    func delete(_ account: String) {
        Keychain.delete(account)
    }

    func has(_ account: String) -> Bool {
        Keychain.has(account)
    }
}

final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    init(initial: [String: String] = [:]) {
        self.storage = initial.filter { !$0.value.isEmpty }
    }

    @discardableResult
    func set(_ value: String, for account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = value
        }
        return true
    }

    func get(_ account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    func delete(_ account: String) {
        _ = set("", for: account)
    }

    func has(_ account: String) -> Bool {
        (get(account) ?? "").isEmpty == false
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}

/// Minimal Keychain wrapper for API keys (AI providers, news, alerts, and exchange keys).
enum Keychain {
    enum Account {
        static let cryptoPanicToken = "news.cryptopanic.token"
        static let telegramBotToken = "alerts.telegram.botToken"
        static let telegramChatId = "alerts.telegram.chatId"
    }

    #if canImport(Security)
    private static let service = "com.apexsignals.app"

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return true }
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        set("", for: account)
    }

    static func has(_ account: String) -> Bool {
        (get(account) ?? "").isEmpty == false
    }
    #else
    private static let fallbackStore = InMemorySecretStore()

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        fallbackStore.set(value, for: account)
    }

    static func get(_ account: String) -> String? {
        fallbackStore.get(account)
    }

    static func delete(_ account: String) {
        fallbackStore.delete(account)
    }

    static func has(_ account: String) -> Bool {
        fallbackStore.has(account)
    }
    #endif
}
