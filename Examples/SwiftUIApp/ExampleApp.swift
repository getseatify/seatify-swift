import Seatify
import SwiftUI

@main
struct ExampleApp: App {
    @State private var licenseManager: LicenseManager

    init() {
        let licenseManager = try! LicenseManager(
            productID: "<product id>",
            publishableKey: "<publishable key>",
            signingKeyID: "<key id>",
            signingKeys: ["<key id>": "<public key in Base64>"],
            licenseFileAlgorithm: .encrypted
        )
        _licenseManager = State(initialValue: licenseManager)
        Task { await licenseManager.start() }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(licenseManager)
        }
    }
}
