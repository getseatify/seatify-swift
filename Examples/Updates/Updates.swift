import Foundation
import Seatify

@main
struct Updates {
    // An application reads its version from CFBundleShortVersionString of the main bundle.
    static let version = "1.0.0"

    static func main() async {
        do {
            try await run()
        } catch {
            print("The program failed:", error.localizedDescription)
        }
    }

    static func run() async throws {
        let distribution = try DistributionClient(
            productID: "<product id>",
            signingKeyID: "<key id>",
            signingKeys: ["<key id>": "<public key in Base64>"]
        )

        // An open product needs no license key.
        let licenseKey = ProcessInfo.processInfo.environment["LICENSE_KEY"]
        let device = try? SystemDeviceIdentity().device()

        let check = try await distribution.checkForUpdate(version: version, licenseKey: licenseKey, device: device)
        guard check.valid else {
            print("The license cannot be used:", check.reason?.rawValue ?? "unknown")
            return
        }
        guard let update = check.update else {
            print("This is the newest version.")
            return
        }

        print("Version \(update.version) is available.")
        guard let artifact = update.artifact else {
            print("The release has no single file for this device.")
            return
        }

        guard let fileURL = try await download(artifact, licenseKey: licenseKey, device: device) else {
            print("The file cannot be downloaded.")
            return
        }
        do {
            try await distribution.verify(artifact, fileAt: fileURL)
        } catch {
            try FileManager.default.removeItem(at: fileURL)
            throw error
        }
        print("The file is verified and can be installed:", fileURL.path)
    }

    static func download(_ artifact: Artifact, licenseKey: String?, device: Device?) async throws -> URL? {
        var request = URLRequest(url: artifact.url)
        if let licenseKey {
            request.setValue(licenseKey, forHTTPHeaderField: "Seatify-License-Key")
            request.setValue(device?.fingerprint, forHTTPHeaderField: "Seatify-Device-Fingerprint")
        }

        let (fileURL, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return fileURL
    }
}
