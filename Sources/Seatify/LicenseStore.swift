import Foundation
import Security

struct LicenseStore: Sendable {
    static let service = "dev.seatify"

    let productID: String
    let accessGroup: String?
    let items: any KeychainItems

    init(productID: String, accessGroup: String?, items: any KeychainItems = SystemKeychainItems()) {
        self.productID = productID
        self.accessGroup = accessGroup
        self.items = items
    }

    func load() throws -> StoredLicense? {
        var (status, data) = items.copyData(matching: query(usesDataProtectionKeychain: true))
        // Without the entitlement, a read from the data protection Keychain answers
        // errSecItemNotFound and not errSecMissingEntitlement. The login Keychain is then read too.
        // This also finds a license that an earlier build without a provisioning profile stored.
        if status == errSecItemNotFound || status == errSecMissingEntitlement {
            (status, data) = items.copyData(matching: query(usesDataProtectionKeychain: false))
        }

        switch status {
        case errSecSuccess:
            guard let data else {
                throw SeatifyError.storageUnavailable(status: errSecDecode)
            }
            return try Self.decode(data)
        case errSecItemNotFound:
            return nil
        default:
            throw SeatifyError.storageUnavailable(status: status)
        }
    }

    func save(_ license: StoredLicense) throws {
        let data = try Self.encode(license)
        var status = write(data, query: query(usesDataProtectionKeychain: true))
        // On macOS, the data protection Keychain needs an entitlement that only a provisioning
        // profile grants. An application without a profile stores the license in the login Keychain.
        if status == errSecMissingEntitlement {
            status = write(data, query: query(usesDataProtectionKeychain: false))
        }

        guard status == errSecSuccess else {
            throw SeatifyError.storageUnavailable(status: status)
        }
    }

    // A license can be in both Keychains when an application gets a provisioning profile in a
    // later build. Both copies are deleted, so a deleted license is never loaded again.
    func delete() throws {
        let dataProtectionStatus = items.delete(matching: query(usesDataProtectionKeychain: true))
        guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(dataProtectionStatus) else {
            throw SeatifyError.storageUnavailable(status: dataProtectionStatus)
        }

        let loginStatus = items.delete(matching: query(usesDataProtectionKeychain: false))
        guard [errSecSuccess, errSecItemNotFound].contains(loginStatus) else {
            throw SeatifyError.storageUnavailable(status: loginStatus)
        }
    }

    private func write(_ data: Data, query: [String: Any]) -> OSStatus {
        let updated = items.update(matching: query, with: [kSecValueData as String: data])
        guard updated == errSecItemNotFound else {
            return updated
        }

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = items.add(attributes)
        // Another call added the item between the update and the add. The value of this call is
        // the newer one, so it replaces that item.
        guard added == errSecDuplicateItem else {
            return added
        }
        return items.update(matching: query, with: [kSecValueData as String: data])
    }

    func query(usesDataProtectionKeychain: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: "license.\(productID)",
            kSecAttrSynchronizable as String: false,
        ]
        if usesDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private struct Payload: Codable {
        static let currentVersion = 1

        struct StoredUser: Codable {
            var externalRef: String
            var email: String?
            var firstName: String?
            var lastName: String?
        }

        struct Refusal: Codable {
            struct License: Codable {
                struct Entitlement: Codable {
                    var code: String
                    var name: String
                }

                var id: String
                var name: String?
                var status: String
                var expired: Bool
                var expiresAt: Date?
                var entitlements: [Entitlement]
                var maxDevices: Int?
                var maxSeats: Int?
                var maxProcesses: Int?
                var verifiedAt: Date
            }

            var reason: String
            var license: License?
        }

        var version: Int
        var licenseKey: String
        var user: StoredUser?
        var latestSeenAt: Date
        var licenseFile: String?
        var heartbeatInterval: Int?
        var processHeartbeatInterval: Int?
        var trial: Bool?
        var refusal: Refusal?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case version, licenseKey, latestSeenAt, licenseFile, heartbeatInterval, processHeartbeatInterval, trial, refusal
            // Version 0.2.0 stored the user under this key. The key stays the same, so each version
            // can read the license that the other version stored.
            case user = "customer"
        }
    }

    static func encode(_ license: StoredLicense) throws -> Data {
        let payload = Payload(
            version: Payload.currentVersion,
            licenseKey: license.licenseKey,
            user: license.user.map {
                Payload.StoredUser(externalRef: $0.externalRef, email: $0.email, firstName: $0.firstName, lastName: $0.lastName)
            },
            latestSeenAt: license.latestSeenAt,
            licenseFile: license.licenseFile,
            heartbeatInterval: license.heartbeatInterval,
            processHeartbeatInterval: license.processHeartbeatInterval,
            trial: license.trial,
            refusal: license.refusal.map { refusal in
                Payload.Refusal(reason: refusal.reason.rawValue, license: refusal.license.map {
                    Payload.Refusal.License(
                        id: $0.id,
                        name: $0.name,
                        status: $0.status.rawValue,
                        expired: $0.expired,
                        expiresAt: $0.expiresAt,
                        entitlements: $0.entitlements.map { Payload.Refusal.License.Entitlement(code: $0.code, name: $0.name) },
                        maxDevices: $0.limits.maxDevices,
                        maxSeats: $0.limits.maxSeats,
                        maxProcesses: $0.limits.maxProcesses,
                        verifiedAt: $0.verifiedAt
                    )
                })
            }
        )
        do {
            let known = try JSONEncoder().encode(payload)
            guard let unknownFields = license.unknownFields else {
                return known
            }
            var object = try JSONSerialization.jsonObject(with: unknownFields) as? [String: Any] ?? [:]
            let knownObject = try JSONSerialization.jsonObject(with: known) as? [String: Any] ?? [:]
            object.merge(knownObject) { _, known in known }
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            throw SeatifyError.storageUnavailable(status: errSecDecode)
        }
    }

    static func decode(_ data: Data) throws -> StoredLicense {
        // A newer version of the SDK raises the version only for a change that this version must
        // not read. Fields that this version does not know are kept for the next save.
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.version == Payload.currentVersion,
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SeatifyError.storageUnavailable(status: errSecDecode)
        }
        for key in Payload.CodingKeys.allCases {
            object[key.rawValue] = nil
        }
        return StoredLicense(
            licenseKey: payload.licenseKey,
            user: payload.user.map {
                LicenseUser(externalRef: $0.externalRef, email: $0.email, firstName: $0.firstName, lastName: $0.lastName)
            },
            latestSeenAt: payload.latestSeenAt,
            licenseFile: payload.licenseFile,
            heartbeatInterval: payload.heartbeatInterval,
            processHeartbeatInterval: payload.processHeartbeatInterval,
            trial: payload.trial ?? false,
            unknownFields: object.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys),
            refusal: payload.refusal.map { refusal in
                StoredRefusal(reason: LicenseReason(rawValue: refusal.reason), license: refusal.license.map {
                    RefusedLicense(
                        id: $0.id,
                        name: $0.name,
                        status: LicenseStatus(rawValue: $0.status),
                        expired: $0.expired,
                        expiresAt: $0.expiresAt,
                        entitlements: $0.entitlements.map { LicenseCheck.Entitlement(code: $0.code, name: $0.name) },
                        limits: LicenseCheck.Limits(maxDevices: $0.maxDevices, maxSeats: $0.maxSeats, maxProcesses: $0.maxProcesses),
                        verifiedAt: $0.verifiedAt
                    )
                })
            }
        )
    }
}
