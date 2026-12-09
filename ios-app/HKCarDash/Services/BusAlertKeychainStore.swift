// Device-local Keychain storage for installation UUID + 32-byte base64url secret.
// Stored together as a single atomic item with ThisDeviceOnly accessibility so
// credentials never migrate to another device via iCloud Keychain or backup.
import Foundation
import Security

protocol BusAlertSecretStorage {
    func read() -> Data?
    @discardableResult func write(_ data: Data) -> Bool
    func delete()
}

final class DeviceLocalKeychainStorage: BusAlertSecretStorage {
    private let service: String
    private let account: String

    init(
        service: String = "com.kmai.hkcardash.bus-alerts",
        account: String = "installation-credentials-v1"
    ) {
        self.service = service
        self.account = account
    }

    func read() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    func write(_ data: Data) -> Bool {
        delete()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

final class BusAlertCredentialStore {
    private let storage: BusAlertSecretStorage

    init(storage: BusAlertSecretStorage = DeviceLocalKeychainStorage()) {
        self.storage = storage
    }

    func loadExisting() -> BusAlertCredentials? {
        guard let data = storage.read(),
              let creds = try? JSONDecoder().decode(BusAlertCredentials.self, from: data),
              creds.isValid else {
            return nil
        }
        return creds
    }

    /// Loads existing valid credentials or atomically creates and persists a new pair.
    func loadOrCreate() -> (credentials: BusAlertCredentials, wasCreated: Bool)? {
        if let existing = loadExisting() {
            return (existing, false)
        }
        guard let created = rotate() else { return nil }
        return (created, true)
    }

    /// Replaces Keychain credentials with a brand-new UUIDv4 + 32-byte base64url secret.
    func rotate() -> BusAlertCredentials? {
        guard let fresh = BusAlertCredentials.generate(),
              let data = try? JSONEncoder().encode(fresh),
              storage.write(data) else {
            return nil
        }
        return fresh
    }

    func clear() {
        storage.delete()
    }
}
