import Foundation
import Security

/// 极简钥匙串封装:仅用于保存 AI API Key,不落 UserDefaults。
enum Keychain {
    private static let service = "com.lifemanager.app"
    private static let account = "glm-api-key"

    static func save(_ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let data = value.data(using: .utf8) else { return }
        var attrs = base
        attrs[kSecValueData as String] = data
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func loadAIKey(for provider: AIProvider) -> String {
        loadGeneric(service: service, accountName: provider.keyAccount)
    }

    static func saveAIKey(_ value: String, for provider: AIProvider) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.keyAccount,
        ]
        let data = Data(AIService.normalizeKey(value).utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attrs = query
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attrs as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw AIError.requestFailed("无法保存到钥匙串（\(status)），请解锁手机后重试。")
        }
    }

    // MARK: 邮箱密码/授权码(每账号一条)

    private static func mailAccountName(_ id: UUID) -> String {
        "mail-\(id.uuidString)"
    }

    static func saveMailSecret(_ value: String, for id: UUID) {
        saveGeneric(value, service: service, accountName: mailAccountName(id))
    }

    static func loadMailSecret(for id: UUID) -> String {
        loadGeneric(service: service, accountName: mailAccountName(id))
    }

    static func deleteMailSecret(for id: UUID) {
        deleteGeneric(service: service, accountName: mailAccountName(id))
    }

    // MARK: 通用实现

    private static func saveGeneric(_ value: String, service: String, accountName: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
        ]
        SecItemDelete(base as CFDictionary)
        guard let data = value.data(using: .utf8) else { return }
        var attrs = base
        attrs[kSecValueData as String] = data
        SecItemAdd(attrs as CFDictionary, nil)
    }

    private static func loadGeneric(service: String, accountName: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func deleteGeneric(service: String, accountName: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
