import Foundation
import Seatify

@main
@MainActor
struct CommandLineTool {
    static let usage = "Use one of these commands: status, watch, activate <license key>, trial, release, forget."

    static func main() async {
        do {
            let manager = try LicenseManager(
                productID: "<product id>",
                publishableKey: "<publishable key>",
                signingKeyID: "<key id>",
                signingKeys: ["<key id>": "<public key in Base64>"],
                licenseFileAlgorithm: .encrypted
            )

            await manager.start()
            await run(Array(CommandLine.arguments.dropFirst()), manager: manager)

            // Only an application with a user interface tells the manager that it quits.
            await manager.stop()
        } catch {
            print("The license manager cannot be created:", error.localizedDescription)
        }
    }

    static func run(_ arguments: [String], manager: LicenseManager) async {
        do {
            switch arguments.first {
            case "status":
                break
            case "watch":
                await watch(manager)
                return
            case "activate" where arguments.count == 2:
                try await manager.activate(licenseKey: arguments[1])
            case "trial":
                try await manager.startTrial()
            case "release":
                try await manager.release()
            case "forget":
                try await manager.forget()
            default:
                print(usage)
                return
            }
            show(manager.state)
        } catch SeatifyError.licenseRefused(let reason) {
            print("The license was refused:", reason.rawValue)
        } catch {
            print("The command failed:", error.localizedDescription)
        }
    }

    static func watch(_ manager: LicenseManager) async {
        let updates = Task {
            for await state in manager.stateUpdates {
                show(state)
            }
        }

        // Without a handler, Ctrl+C ends the program before it can call stop().
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { updates.cancel() }
        interrupt.resume()

        await updates.value
        interrupt.cancel()
    }

    static func show(_ state: LicenseManager.State) {
        switch state {
        case .loading:
            print("The license is loading.")
        case .unlicensed:
            print("This device has no license.")
        case .licensed(let license):
            print("The license is active.")
            for entitlement in license.entitlements {
                print("The license includes \(entitlement.name).")
            }
        case .trial(let license):
            print("The trial ends on \(license.expiresAt?.formatted() ?? "an unknown date").")
        case .trialEnded:
            print("The trial has ended.")
        case .refused(let reason, _):
            print("The license cannot be used:", reason.rawValue)
        case .unverified:
            print("Connect to the internet to check the license.")
        case .storageUnavailable(let status):
            print("The stored license cannot be read. The status of the Keychain is \(status).")
        @unknown default:
            print("The license cannot be used.")
        }
    }
}
