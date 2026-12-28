import Seatify
import SwiftUI

struct LicensedView: View {
    @Environment(LicenseManager.self) private var licenseManager
    @State private var problem: String?

    let license: LicenseManager.License

    // The release date of this build. Perpetual fallback compares it with the expiry date.
    private static let releaseDate = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!

    var body: some View {
        VStack {
            if includesThisVersion {
                Text("The license is active.")
                ForEach(license.entitlements, id: \.code) { entitlement in
                    Text("The license includes \(entitlement.name).")
                }
            } else {
                Text("Your license does not include this version. Renew the license to use it.")
            }

            if let connectBefore {
                Text("Connect to the internet before \(connectBefore.formatted()) to keep the license.")
            }

            Button("Remove the license from this device") {
                Task { await release() }
            }

            if let problem {
                Text(problem)
            }
        }
        .padding()
    }

    private var includesThisVersion: Bool {
        guard license.expired, let expiresAt = license.expiresAt else {
            return true
        }
        return Self.releaseDate <= expiresAt
    }

    private var connectBefore: Date? {
        guard licenseManager.lastError != nil,
              let expiry = license.licenseFileExpiresAt,
              expiry.timeIntervalSinceNow < 3 * 86_400
        else { return nil }
        return expiry
    }

    private func release() async {
        do {
            try await licenseManager.release()
        } catch {
            problem = "The license cannot be removed. Check the internet connection."
        }
    }
}
