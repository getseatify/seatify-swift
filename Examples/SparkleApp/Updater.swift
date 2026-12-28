import Foundation
import Seatify
import Sparkle

@MainActor
final class Updater {
    // The updater controller does not keep a reference to its delegate.
    private let delegate: UpdaterDelegate
    private let controller: SPUStandardUpdaterController

    init(distribution: DistributionClient) {
        delegate = UpdaterDelegate(distribution: distribution)
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: delegate,
            userDriverDelegate: nil
        )
    }

    func follow(_ licenseManager: LicenseManager) async {
        var updaterStarted = false

        for await state in licenseManager.stateUpdates {
            switch state {
            case .licensed(let license), .trial(let license):
                var headers = ["Seatify-License-Key": license.licenseKey]
                headers["Seatify-Device-Fingerprint"] = try? SystemDeviceIdentity().device().fingerprint
                controller.updater.httpHeaders = headers
            default:
                // The Distribution API refuses the key of a refused license, also for an open product.
                controller.updater.httpHeaders = nil
            }

            // The first check of Sparkle must already have the license key.
            if state != .loading && !updaterStarted {
                controller.startUpdater()
                updaterStarted = true
            }
        }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}

final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    private let distribution: DistributionClient

    init(distribution: DistributionClient) {
        self.distribution = distribution
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return distribution.appcastURL(version: version).absoluteString
    }
}
