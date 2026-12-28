import Foundation
import Seatify

@main
struct LicenseClientTool {
    static let usage = "Use one of these commands: claim <license key>, trial, validate, release."
    static let signingKeys = ["<key id>": "<public key in Base64>"]

    static func main() async {
        do {
            let client = try LicenseClient(
                publishableKey: "<publishable key>",
                signingKeyID: "<key id>",
                signingKeys: signingKeys
            )
            let arguments = Array(CommandLine.arguments.dropFirst())

            switch arguments.first {
            case "claim" where arguments.count == 2:
                try await claim(arguments[1], client: client)
            case "trial":
                try await startTrial(client: client)
            case "validate":
                try await validate(client: client)
            case "release":
                try await release(client: client)
            default:
                print(usage)
            }
        } catch {
            print("The command failed:", error.localizedDescription)
        }
    }

    static func claim(_ licenseKey: String, client: LicenseClient) async throws {
        // Pass a user too when the policy binds users.
        let check = try await client.claim(licenseKey: licenseKey)
        guard check.valid else {
            print("The license was refused:", check.reason?.rawValue ?? "unknown")
            return
        }

        print("The license is claimed for this device.")
        try await checkOut(SavedLicense(licenseKey: licenseKey, latestSeenAt: check.signedAt), client: client)
    }

    static func startTrial(client: LicenseClient) async throws {
        let start = try await client.startTrial()

        // An ended or a suspended trial also has its license key. The vendor can extend the trial.
        guard let licenseKey = start.licenseKey else {
            print("The trial was refused:", start.check.reason?.rawValue ?? "unknown")
            return
        }
        let license = SavedLicense(licenseKey: licenseKey, latestSeenAt: start.check.signedAt)
        try license.save()

        if start.check.valid {
            print("The trial ends on \(start.check.license?.expiresAt?.formatted() ?? "an unknown date").")
            try await checkOut(license, client: client)
        } else {
            print("The trial cannot be used:", start.check.reason?.rawValue ?? "unknown")
        }
    }

    static func validate(client: LicenseClient) async throws {
        guard var license = try SavedLicense.load() else {
            print("No license is stored.")
            return
        }

        let check: LicenseCheck
        do {
            check = try await client.validate(licenseKey: license.licenseKey)
        } catch SeatifyError.network, SeatifyError.invalidSignature {
            try validateOffline(license)
            return
        }

        license.latestSeenAt = max(license.latestSeenAt, check.signedAt)
        guard check.valid else {
            print("The license cannot be used:", check.reason?.rawValue ?? "unknown")
            // The stored file would still grant access without a network.
            license.licenseFile = nil
            try license.save()
            return
        }

        print("Seatify confirmed the license.")
        try await checkOut(license, client: client)
    }

    static func checkOut(_ license: SavedLicense, client: LicenseClient) async throws {
        var license = license
        let checkOut = try await client.checkOut(licenseKey: license.licenseKey)

        if checkOut.valid, let licenseFile = checkOut.licenseFile {
            license.licenseFile = licenseFile
            license.latestSeenAt = max(license.latestSeenAt, checkOut.signedAt)
        } else {
            print("The license has no license file:", checkOut.reason?.rawValue ?? "unknown")
            license.licenseFile = nil
        }
        try license.save()
    }

    static func validateOffline(_ license: SavedLicense) throws {
        guard let licenseFile = license.licenseFile else {
            print("Connect to the internet to check the license.")
            return
        }

        let contents = try LicenseFile.open(
            licenseFile,
            licenseKey: license.licenseKey,
            signingKeys: signingKeys,
            algorithm: .encrypted
        )
        let check = try contents.check(latestSeenAt: license.latestSeenAt)

        // A clock that is set back later cannot make this file valid again.
        var license = license
        license.latestSeenAt = check.latestSeenAt
        try license.save()

        if check.valid {
            print("The license file confirmed the license.")
        } else {
            print("The license cannot be used:", check.reason?.rawValue ?? "unknown")
        }
    }

    static func release(client: LicenseClient) async throws {
        guard let license = try SavedLicense.load() else {
            print("No license is stored.")
            return
        }

        let release = try await client.release(licenseKey: license.licenseKey)
        // After notClaimed, the device holds no device slot, so the stored license is removed too.
        guard release.released || release.reason == .notClaimed else {
            print("The license was not released:", release.reason?.rawValue ?? "unknown")
            return
        }
        try SavedLicense.remove()
        print("The device slot is free for another device.")
    }
}
