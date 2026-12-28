import Seatify
import SwiftUI

struct ContentView: View {
    @Environment(LicenseManager.self) private var licenseManager

    var body: some View {
        switch licenseManager.state {
        case .loading:
            ProgressView()
        case .licensed(let license):
            LicensedView(license: license)
        case .trial(let license):
            VStack {
                if let trialEnd = license.expiresAt {
                    Text("The trial ends on \(trialEnd.formatted(date: .long, time: .shortened)).")
                }
                LicensedView(license: license)
                ActivationView(message: "Enter your license key after you buy a license.")
            }
        case .unlicensed:
            ActivationView(message: "Enter your license key, or start a trial.", offersTrial: true)
        case .trialEnded:
            ActivationView(message: "The trial has ended. Buy a license to continue.")
        case .refused(let reason, _):
            RefusedView(reason: reason)
        case .unverified:
            ConnectView()
        case .storageUnavailable:
            StorageView()
        @unknown default:
            ActivationView(message: "Enter your license key.")
        }
    }
}

struct RefusedView: View {
    @Environment(LicenseManager.self) private var licenseManager
    let reason: LicenseReason

    var body: some View {
        switch reason {
        case .processLimitReached:
            Text("Close another copy of the application first.")
        case .notClaimed:
            VStack {
                Text("This device was removed from the license.")
                Button("Use the license on this device again") {
                    Task {
                        if let licenseKey = licenseManager.storedLicenseKey {
                            try? await licenseManager.activate(licenseKey: licenseKey, user: licenseManager.storedUser)
                        }
                    }
                }
            }
        case .expired:
            ActivationView(message: "The license has expired. Renew the license, or enter another key.")
        default:
            ActivationView(message: "This license cannot be used. Enter another key.")
        }
    }
}

struct ConnectView: View {
    @Environment(LicenseManager.self) private var licenseManager

    var body: some View {
        VStack {
            Text("Connect to the internet to check the license.")
            Button("Try again") {
                Task { try? await licenseManager.refresh() }
            }
        }
    }
}

struct StorageView: View {
    @Environment(LicenseManager.self) private var licenseManager

    var body: some View {
        VStack {
            Text("The stored license cannot be read.")
            Button("Try again") {
                Task { await licenseManager.start() }
            }
            Button("Remove the stored license") {
                Task { try? await licenseManager.forget() }
            }
        }
    }
}
