import Seatify
import SwiftUI

@main
struct SparkleApp: App {
    @State private var licenseManager: LicenseManager
    private let updater: Updater

    init() {
        let signingKeys = ["<key id>": "<public key in Base64>"]
        let licenseManager = try! LicenseManager(
            productID: "<product id>",
            publishableKey: "<publishable key>",
            signingKeyID: "<key id>",
            signingKeys: signingKeys,
            licenseFileAlgorithm: .encrypted
        )
        let distribution = try! DistributionClient(
            productID: "<product id>",
            signingKeyID: "<key id>",
            signingKeys: signingKeys
        )
        let updater = Updater(distribution: distribution)

        _licenseManager = State(initialValue: licenseManager)
        self.updater = updater
        Task { await licenseManager.start() }
        Task { await updater.follow(licenseManager) }
    }

    var body: some Scene {
        WindowGroup {
            Text("Choose Check for Updates in the application menu.")
                .padding()
                .environment(licenseManager)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
            }
        }
    }
}
