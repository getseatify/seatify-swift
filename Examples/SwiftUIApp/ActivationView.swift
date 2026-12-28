import Seatify
import SwiftUI

struct ActivationView: View {
    @Environment(LicenseManager.self) private var licenseManager
    @State private var licenseKey = ""
    @State private var problem: String?
    @State private var trialIsAvailable = true

    let message: String
    var offersTrial = false

    var body: some View {
        VStack {
            Text(message)
            TextField("License key", text: $licenseKey)
            Button("Activate") {
                Task { await activate() }
            }

            if licenseManager.isTrialStartPending {
                Text("The trial starts when this device is connected to the internet.")
            } else if offersTrial, trialIsAvailable {
                Button("Start the trial") {
                    Task { await startTrial() }
                }
            }

            if let problem {
                Text(problem)
            }
        }
        .padding()
    }

    private func activate() async {
        do {
            // Pass a user too when the policy binds users.
            try await licenseManager.activate(licenseKey: licenseKey)
            problem = nil
        } catch SeatifyError.licenseRefused(let reason) {
            switch reason {
            case .licenseNotFound, .productMismatch:
                problem = "This license key is not correct."
            case .deviceLimitReached:
                problem = "This license is already in use on the maximum number of devices."
            case .suspended:
                problem = "This license is suspended."
            default:
                problem = "This license cannot be used."
            }
        } catch {
            problem = "The license cannot be checked. Check the internet connection."
        }
    }

    private func startTrial() async {
        do {
            try await licenseManager.startTrial()
            problem = nil
        } catch SeatifyError.licenseRefused(.trialNotEnabled) {
            trialIsAvailable = false
        } catch {
            problem = "The trial cannot be started. Check the internet connection."
        }
    }
}
