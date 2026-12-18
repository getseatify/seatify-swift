import Foundation
import Security
@testable import Seatify

// The real Keychain is never used in the tests. The macOS login Keychain shows a dialog that stops
// the test run, and a test bundle without a host application gets errSecMissingEntitlement.
final class InMemoryKeychain: KeychainItems, @unchecked Sendable {
    struct ItemID: Hashable {
        var service: String?
        var account: String?
        var accessGroup: String?
        var dataProtection: Bool
    }

    enum Operation: Equatable {
        case copy, add, update, delete
    }

    private let lock = NSLock()
    private var storedItems: [ItemID: [String: Any]] = [:]
    private var recordedOperations: [Operation] = []

    var hasDataProtectionEntitlement: Bool
    var failingStatus: [Operation: OSStatus] = [:]
    var beforeAdd: ((InMemoryKeychain) -> Void)?

    init(hasDataProtectionEntitlement: Bool = true) {
        self.hasDataProtectionEntitlement = hasDataProtectionEntitlement
    }

    var items: [ItemID: [String: Any]] {
        locked { storedItems }
    }

    var operations: [Operation] {
        locked { recordedOperations }
    }

    func put(_ data: Data, for id: ItemID) {
        locked { storedItems[id] = [kSecValueData as String: data] }
    }

    func copyData(matching query: [String: Any]) -> (OSStatus, Data?) {
        locked {
            if let status = refusal(of: .copy, query: query) {
                return (status, nil)
            }
            guard let item = storedItems[Self.id(of: query)] else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, item[kSecValueData as String] as? Data)
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        beforeAdd?(self)
        return locked {
            if let status = refusal(of: .add, query: attributes) {
                return status
            }
            let id = Self.id(of: attributes)
            guard storedItems[id] == nil else {
                return errSecDuplicateItem
            }
            storedItems[id] = attributes
            return errSecSuccess
        }
    }

    func update(matching query: [String: Any], with attributes: [String: Any]) -> OSStatus {
        locked {
            if let status = refusal(of: .update, query: query) {
                return status
            }
            let id = Self.id(of: query)
            guard var item = storedItems[id] else {
                return errSecItemNotFound
            }
            item.merge(attributes) { $1 }
            storedItems[id] = item
            return errSecSuccess
        }
    }

    func delete(matching query: [String: Any]) -> OSStatus {
        locked {
            if let status = refusal(of: .delete, query: query) {
                return status
            }
            return storedItems.removeValue(forKey: Self.id(of: query)) == nil ? errSecItemNotFound : errSecSuccess
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func refusal(of operation: Operation, query: [String: Any]) -> OSStatus? {
        recordedOperations.append(operation)
        // macOS answers a read without the entitlement as if the item did not exist.
        if query[kSecUseDataProtectionKeychain as String] as? Bool == true, !hasDataProtectionEntitlement {
            return operation == .copy ? errSecItemNotFound : errSecMissingEntitlement
        }
        return failingStatus[operation]
    }

    static func id(of query: [String: Any]) -> ItemID {
        ItemID(
            service: query[kSecAttrService as String] as? String,
            account: query[kSecAttrAccount as String] as? String,
            accessGroup: query[kSecAttrAccessGroup as String] as? String,
            dataProtection: query[kSecUseDataProtectionKeychain as String] as? Bool == true
        )
    }
}
