import Foundation
import Security
import Testing
@testable import Seatify

@Suite struct LicenseStoreTests {
    static let license = StoredLicense(
        licenseKey: "ABCDE-FGHIJ-KLMNO-PQRST-UVWXY",
        user: LicenseUser(externalRef: "user-42", email: "anna@example.com", firstName: "Anna", lastName: "Berg"),
        latestSeenAt: Date(timeIntervalSince1970: 1_797_000_000.25),
        licenseFile: "-----BEGIN LICENSE FILE-----\nabc\n-----END LICENSE FILE-----\n"
    )

    @Test func aSavedLicenseIsLoadedAgain() throws {
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain())

        try store.save(Self.license)

        #expect(try store.load() == Self.license)
    }

    @Test func aLicenseWithoutUserAndFileIsLoadedAgain() throws {
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain())
        let license = StoredLicense(licenseKey: "KEY", user: nil, latestSeenAt: Date(timeIntervalSince1970: 0), licenseFile: nil)

        try store.save(license)

        #expect(try store.load() == license)
    }

    @Test(arguments: [
        StoredRefusal(reason: .licenseNotFound, license: nil),
        StoredRefusal(reason: .unknown("new_reason"), license: RefusedLicense(
            id: "lic00000000000001",
            name: "ATLAS Perpetual Desktop #0016",
            status: .expired,
            expired: true,
            expiresAt: Date(timeIntervalSince1970: 1_796_000_000),
            entitlements: [LicenseCheck.Entitlement(code: "API_ACCESS", name: "API Access")],
            limits: LicenseCheck.Limits(maxDevices: 6, maxSeats: nil, maxProcesses: 1),
            verifiedAt: Date(timeIntervalSince1970: 1_797_000_000.5)
        )),
    ])
    func aRefusalIsLoadedAgain(refusal: StoredRefusal) throws {
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain())
        var license = Self.license
        license.refusal = refusal

        try store.save(license)

        #expect(try store.load() == license)
    }

    @Test func aTrialIsLoadedAgain() throws {
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain())
        var license = Self.license
        license.trial = true

        try store.save(license)

        #expect(try store.load()?.trial == true)
    }

    @Test func aValueWithoutTheTrialFieldIsNotATrial() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        let value = #"{"version":1,"licenseKey":"KEY","latestSeenAt":0}"#
        keychain.put(Data(value.utf8), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true)))

        #expect(try store.load()?.trial == false)
    }

    @Test func aLicenseThatVersion020StoredIsLoadedWithItsUser() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        let value = #"{"version":1,"licenseKey":"KEY","customer":{"externalRef":"user-42","email":"anna@example.com","firstName":"Anna","lastName":"Berg"},"latestSeenAt":0,"trial":false}"#
        keychain.put(Data(value.utf8), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true)))

        let license = try #require(try store.load())

        #expect(license.user == LicenseUser(externalRef: "user-42", email: "anna@example.com", firstName: "Anna", lastName: "Berg"))
        #expect(license.unknownFields == nil)
    }

    @Test func theUserIsStoredUnderTheKeyThatVersion020Reads() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: LicenseStore.encode(Self.license)) as? [String: Any])

        let customer = try #require(object["customer"] as? [String: String])
        #expect(customer == ["externalRef": "user-42", "email": "anna@example.com", "firstName": "Anna", "lastName": "Berg"])
        #expect(object["user"] == nil)
    }

    @Test func noStoredLicenseLoadsNil() throws {
        #expect(try LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain()).load() == nil)
    }

    @Test func theItemStaysOnThisDeviceAndIsNotSynced() throws {
        let keychain = InMemoryKeychain()
        try LicenseStore(productID: "prod_1", accessGroup: "TEAMID.dev.example.shared", items: keychain).save(Self.license)

        let attributes = try #require(keychain.items.values.first)
        #expect(keychain.items.count == 1)
        #expect(attributes[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(attributes[kSecAttrService as String] as? String == "dev.seatify")
        #expect(attributes[kSecAttrAccount as String] as? String == "license.prod_1")
        #expect(attributes[kSecAttrAccessGroup as String] as? String == "TEAMID.dev.example.shared")
        #expect(attributes[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(attributes[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test func aSecondSaveReplacesTheValue() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        var license = Self.license

        try store.save(license)
        license.latestSeenAt = license.latestSeenAt.addingTimeInterval(60)
        license.licenseFile = nil
        try store.save(license)

        #expect(try store.load() == license)
        #expect(keychain.items.count == 1)
        #expect(keychain.operations == [.update, .add, .update, .copy])
    }

    @Test func anItemThatAnotherCallAddedFirstIsReplaced() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        let other = StoredLicense(licenseKey: "OTHER", user: nil, latestSeenAt: Date(timeIntervalSince1970: 0), licenseFile: nil)
        keychain.beforeAdd = { keychain in
            keychain.beforeAdd = nil
            keychain.put(try! LicenseStore.encode(other), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true)))
        }

        try store.save(Self.license)

        #expect(try store.load() == Self.license)
        #expect(keychain.items.count == 1)
    }

    @Test func twoProductsAreKeptApart() throws {
        let keychain = InMemoryKeychain()
        let first = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        let second = LicenseStore(productID: "prod_2", accessGroup: nil, items: keychain)
        var other = Self.license
        other.licenseKey = "SECOND"

        try first.save(Self.license)
        try second.save(other)
        try first.delete()

        #expect(try first.load() == nil)
        #expect(try second.load() == other)
    }

    @Test func aDeletedLicenseIsGone() throws {
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain())

        try store.save(Self.license)
        try store.delete()

        #expect(try store.load() == nil)
    }

    @Test func aDeleteWithoutAStoredLicenseSucceeds() throws {
        try LicenseStore(productID: "prod_1", accessGroup: nil, items: InMemoryKeychain()).delete()
    }

    @Test func withoutTheEntitlementTheLoginKeychainIsUsed() throws {
        let keychain = InMemoryKeychain(hasDataProtectionEntitlement: false)
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)

        try store.save(Self.license)
        #expect(try store.load() == Self.license)
        #expect(keychain.items.keys.map(\.dataProtection) == [false])

        try store.delete()
        #expect(keychain.items.isEmpty)
    }

    @Test func aLicenseInTheLoginKeychainIsFoundAfterAProfileIsAdded() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        keychain.put(try LicenseStore.encode(Self.license), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: false)))

        #expect(try store.load() == Self.license)
    }

    @Test func theDataProtectionKeychainIsReadFirst() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        var older = Self.license
        older.licenseKey = "OLDER"
        keychain.put(try LicenseStore.encode(older), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: false)))

        try store.save(Self.license)

        #expect(try store.load() == Self.license)
        #expect(keychain.operations.suffix(1) == [.copy])
    }

    @Test func aDeleteRemovesTheLicenseFromBothKeychains() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        keychain.put(try LicenseStore.encode(Self.license), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: false)))
        try store.save(Self.license)

        try store.delete()

        #expect(keychain.items.isEmpty)
        #expect(try store.load() == nil)
    }

    @Test(arguments: [InMemoryKeychain.Operation.copy, .update, .add, .delete])
    func aKeychainErrorThrows(operation: InMemoryKeychain.Operation) {
        let keychain = InMemoryKeychain()
        keychain.failingStatus[operation] = errSecInteractionNotAllowed
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)

        #expect(throws: SeatifyError.storageUnavailable(status: errSecInteractionNotAllowed)) {
            switch operation {
            case .copy: _ = try store.load()
            case .update, .add: try store.save(Self.license)
            case .delete: try store.delete()
            }
        }
    }

    @Test(arguments: [InMemoryKeychain.Operation.copy, .update, .delete])
    func aMissingEntitlementInBothKeychainsThrows(operation: InMemoryKeychain.Operation) {
        let keychain = InMemoryKeychain()
        keychain.failingStatus = [.copy: errSecMissingEntitlement, .update: errSecMissingEntitlement, .delete: errSecMissingEntitlement]
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)

        #expect(throws: SeatifyError.storageUnavailable(status: errSecMissingEntitlement)) {
            switch operation {
            case .copy: _ = try store.load()
            case .update, .add: try store.save(Self.license)
            case .delete: try store.delete()
            }
        }
    }

    @Test(arguments: [
        "not json",
        #"{"licenseKey":"KEY","latestSeenAt":0}"#,
        #"{"version":2,"licenseKey":"KEY","latestSeenAt":0}"#,
    ])
    func aValueThatCannotBeReadThrows(value: String) {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        keychain.put(Data(value.utf8), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true)))

        #expect(throws: SeatifyError.storageUnavailable(status: errSecDecode)) {
            try store.load()
        }
    }

    @Test func aFieldOfANewerVersionIsLoadedAndKeptBySave() throws {
        let keychain = InMemoryKeychain()
        let store = LicenseStore(productID: "prod_1", accessGroup: nil, items: keychain)
        let value = #"{"version":1,"licenseKey":"KEY","latestSeenAt":0,"licenseFile":"FILE","newerField":{"a":[1,2]}}"#
        keychain.put(Data(value.utf8), for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true)))

        var license = try #require(try store.load())
        #expect(license.licenseKey == "KEY")
        license.licenseFile = nil
        license.trial = true
        try store.save(license)

        let saved = try #require(keychain.copyData(matching: store.query(usesDataProtectionKeychain: true)).1)
        let object = try JSONSerialization.jsonObject(with: saved) as? [String: Any]
        #expect((object?["newerField"] as? [String: Any])?["a"] as? [Int] == [1, 2])
        #expect(object?["licenseFile"] == nil)
        #expect(object?["trial"] as? Bool == true)
        #expect(try store.load() == license)
    }

    @Test func theStoredValueHasAVersion() throws {
        let object = try JSONSerialization.jsonObject(with: LicenseStore.encode(Self.license)) as? [String: Any]

        #expect(object?["version"] as? Int == 1)
        #expect(object?["licenseKey"] as? String == Self.license.licenseKey)
    }
}
