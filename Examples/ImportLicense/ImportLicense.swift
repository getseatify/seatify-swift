import Foundation
import Seatify

@main
@MainActor
struct ImportLicense {
    struct OldLicense {
        let licenseKey: String
        let licenseFile: String
        let user: LicenseUser?
    }

    static func main() async {
        do {
            try await run()
        } catch {
            print("The program failed:", error.localizedDescription)
        }
    }

    static func run() async throws {
        let manager = try LicenseManager(
            productID: "<product id>",
            publishableKey: "<publishable key>",
            signingKeyID: "<key id>",
            signingKeys: ["<key id>": "<public key in Base64>"],
            licenseFileAlgorithm: .encrypted
        )
        await manager.start()

        if manager.state == .unlicensed, let oldLicense = try loadOldLicense() {
            do {
                try await manager.importLicense(
                    licenseKey: oldLicense.licenseKey,
                    user: oldLicense.user,
                    licenseFile: oldLicense.licenseFile
                )
            } catch {
                // The device already has a device slot, and the claim uses the same slot.
                try await manager.activate(licenseKey: oldLicense.licenseKey, user: oldLicense.user)
            }
            // Delete the old license here. After an error, the program does not reach this line, and
            // the old license stays for the next start.
        }

        print("The license key of the manager is \(manager.storedLicenseKey ?? "not set").")
        await manager.stop()
    }

    // This program reads the license from its arguments. Your application reads it from the place
    // where the earlier version stored it.
    static func loadOldLicense() throws -> OldLicense? {
        guard CommandLine.arguments.count == 3 else {
            print("Pass the license key and the path of the license file.")
            return nil
        }
        return OldLicense(
            licenseKey: CommandLine.arguments[1],
            licenseFile: try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8),
            user: nil
        )
    }
}
