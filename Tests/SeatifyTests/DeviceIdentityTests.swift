import Foundation
import Testing
@testable import Seatify

@Suite struct DeviceIdentityTests {
    @Test func aDeviceIsItsOwnIdentity() {
        let device = Device(fingerprint: "custom-fingerprint", hostname: "studio-mac")

        #expect(device.device() == device)
    }

    #if os(macOS)
    @Test func theFingerprintIsTheSameOnEachCall() throws {
        let identity = SystemDeviceIdentity()

        #expect(try identity.device().fingerprint == identity.device().fingerprint)
    }

    @Test func theFingerprintIsTheHashOfThePlatformUUID() throws {
        let output = try Self.run("/usr/sbin/ioreg", "-rd1", "-c", "IOPlatformExpertDevice")
        let line = try #require(output.split(separator: "\n").first { $0.contains("\"IOPlatformUUID\"") })
        let uuid = try #require(line.split(separator: "\"").last)

        let fingerprint = try SystemDeviceIdentity().device().fingerprint

        #expect(fingerprint == SystemDeviceIdentity.hexSHA256(String(uuid)))
        #expect(fingerprint.count == 64)
        #expect(fingerprint.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(!fingerprint.contains(uuid.lowercased()))
    }

    @Test func theHashIsSHA256InLowerCaseHex() {
        #expect(SystemDeviceIdentity.hexSHA256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func theDefaultIdentitySendsNoHostname() throws {
        #expect(try SystemDeviceIdentity().device().hostname == nil)
    }

    @Test func theHostnameIsTheComputerNameWhenTheApplicationAsks() throws {
        let computerName = try Self.run("/usr/sbin/scutil", "--get", "ComputerName")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        #expect(try SystemDeviceIdentity(includesHostname: true).device().hostname == computerName)
    }

    @Test func aLongComputerNameIsCutTo191Characters() throws {
        let hostname = try #require(SystemDeviceIdentity.hostname(fromComputerName: String(repeating: "é", count: 200)))

        #expect(hostname.unicodeScalars.count == 191)
    }

    @Test(arguments: [nil, "", "  \n"])
    func anEmptyComputerNameIsNoHostname(computerName: String?) {
        #expect(SystemDeviceIdentity.hostname(fromComputerName: computerName) == nil)
    }

    private static func run(_ path: String, _ arguments: String...) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    #endif

    @Test func theKeychainFingerprintIsAStoredLowerCaseUUID() throws {
        let items = FakeKeychainItems()
        let keychain = KeychainFingerprint(accessGroup: nil, service: "dev.seatify", items: items)

        let fingerprint = try keychain.fingerprint()

        #expect(UUID(uuidString: fingerprint) != nil)
        #expect(fingerprint == fingerprint.lowercased())
        #expect(try keychain.fingerprint() == fingerprint)
        #expect(items.added.count == 1)
    }

    @Test func theKeychainItemStaysOnThisDeviceAndIsNotSynced() throws {
        let items = FakeKeychainItems()
        _ = try KeychainFingerprint(accessGroup: "TEAMID.dev.example.shared", service: "dev.seatify", items: items).fingerprint()

        let attributes = try #require(items.added.first)
        #expect(attributes[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(attributes[kSecAttrService as String] as? String == "dev.seatify")
        #expect(attributes[kSecAttrAccount as String] as? String == "device-fingerprint")
        #expect(attributes[kSecAttrAccessGroup as String] as? String == "TEAMID.dev.example.shared")
        #expect(attributes[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test func aStoredKeychainFingerprintIsKept() throws {
        let items = FakeKeychainItems(stored: Data("stored-fingerprint".utf8))

        #expect(try KeychainFingerprint(accessGroup: nil, service: "dev.seatify", items: items).fingerprint() == "stored-fingerprint")
        #expect(items.added.isEmpty)
    }

    @Test func aFingerprintThatAnotherCallStoredFirstIsUsed() throws {
        let items = FakeKeychainItems(storeOnAdd: Data("other-fingerprint".utf8))

        #expect(try KeychainFingerprint(accessGroup: nil, service: "dev.seatify", items: items).fingerprint() == "other-fingerprint")
    }

    @Test(arguments: [errSecInteractionNotAllowed, errSecMissingEntitlement])
    func aKeychainThatCannotBeReadThrows(status: OSStatus) {
        let items = FakeKeychainItems(copyStatus: status)

        #expect(throws: SeatifyError.fingerprintUnavailable(status: status)) {
            try KeychainFingerprint(accessGroup: nil, service: "dev.seatify", items: items).fingerprint()
        }
    }

    @Test func aKeychainThatCannotStoreThrows() {
        let items = FakeKeychainItems(addStatus: errSecInteractionNotAllowed)

        #expect(throws: SeatifyError.fingerprintUnavailable(status: errSecInteractionNotAllowed)) {
            try KeychainFingerprint(accessGroup: nil, service: "dev.seatify", items: items).fingerprint()
        }
    }
}

final class FakeKeychainItems: KeychainItems, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    private var addedAttributes: [[String: Any]] = []
    private let storeOnAdd: Data?
    private let copyStatus: OSStatus?
    private let addStatus: OSStatus?

    init(stored: Data? = nil, storeOnAdd: Data? = nil, copyStatus: OSStatus? = nil, addStatus: OSStatus? = nil) {
        self.stored = stored
        self.storeOnAdd = storeOnAdd
        self.copyStatus = copyStatus
        self.addStatus = addStatus
    }

    var added: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return addedAttributes
    }

    func copyData(matching query: [String: Any]) -> (OSStatus, Data?) {
        lock.lock()
        defer { lock.unlock() }
        if let copyStatus {
            return (copyStatus, nil)
        }
        return stored.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let addStatus {
            return addStatus
        }
        // The fake stores another fingerprint first, as a call on another thread would.
        if let storeOnAdd {
            stored = storeOnAdd
        }
        if stored != nil {
            return errSecDuplicateItem
        }
        addedAttributes.append(attributes)
        stored = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func update(matching query: [String: Any], with attributes: [String: Any]) -> OSStatus {
        errSecUnimplemented
    }

    func delete(matching query: [String: Any]) -> OSStatus {
        errSecUnimplemented
    }
}
