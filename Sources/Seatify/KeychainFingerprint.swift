import Foundation
import Security

protocol KeychainItems: Sendable {
    func copyData(matching query: [String: Any]) -> (OSStatus, Data?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(matching query: [String: Any], with attributes: [String: Any]) -> OSStatus
    func delete(matching query: [String: Any]) -> OSStatus
}

struct SystemKeychainItems: KeychainItems {
    func copyData(matching query: [String: Any]) -> (OSStatus, Data?) {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(matching query: [String: Any], with attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func delete(matching query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

struct KeychainFingerprint: Sendable {
    let accessGroup: String?
    let service: String
    let items: any KeychainItems

    func fingerprint() throws -> String {
        if let stored = try storedFingerprint() {
            return stored
        }

        let fingerprint = UUID().uuidString.lowercased()
        var attributes = query()
        attributes[kSecValueData as String] = Data(fingerprint.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = items.add(attributes)
        switch status {
        case errSecSuccess:
            return fingerprint
        case errSecDuplicateItem:
            // Another call stored a fingerprint between the read and the add. That fingerprint is
            // used, so the device keeps one fingerprint.
            guard let stored = try storedFingerprint() else {
                throw SeatifyError.fingerprintUnavailable(status: status)
            }
            return stored
        default:
            throw SeatifyError.fingerprintUnavailable(status: status)
        }
    }

    private func storedFingerprint() throws -> String? {
        let (status, data) = items.copyData(matching: query())
        switch status {
        case errSecSuccess:
            guard let data, let fingerprint = String(data: data, encoding: .utf8), !fingerprint.isEmpty else {
                throw SeatifyError.fingerprintUnavailable(status: errSecDecode)
            }
            return fingerprint
        case errSecItemNotFound:
            return nil
        default:
            throw SeatifyError.fingerprintUnavailable(status: status)
        }
    }

    func query() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "device-fingerprint",
            kSecAttrSynchronizable as String: false,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}
