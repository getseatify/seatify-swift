# Seatify for Swift

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fgetseatify%2Fseatify-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/getseatify/seatify-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fgetseatify%2Fseatify-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/getseatify/seatify-swift)

The Seatify Swift SDK keeps the Seatify license of a macOS or iOS application valid. It also starts trials and checks for updates. Every answer from Seatify is verified against the signing keys that the application embeds.

## Requirements

- macOS 12 or later, or iOS 15 or later
- The license manager needs macOS 14 or later, or iOS 17 or later.
- Xcode 16 or later

The package has no dependencies.

## Installation

Add the package to `Package.swift`:

```swift
.package(url: "https://github.com/getseatify/seatify-swift.git", from: "0.3.0")
```

Then add the product to your target:

```swift
.product(name: "Seatify", package: "seatify-swift")
```

In Xcode, choose **File > Add Package Dependencies** and enter the same URL.

## Usage

Copy the product ID and the publishable key of your product from the Seatify dashboard. Also copy the key ID and the public key of your signing key. Embed these values in your application.

### Keep the license

`LicenseManager` stores the license in the Keychain. It validates the license, sends the heartbeats and falls back to the license file when the License API cannot be reached.

```swift
import Seatify

let licenseManager = try LicenseManager(
    productID: "<product id>",
    publishableKey: "<publishable key>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"],
    licenseFileAlgorithm: .encrypted
)

await licenseManager.start()

switch licenseManager.state {
case .licensed(let license), .trial(let license):
    unlockFeatures(license.entitlements)
case .unlicensed, .trialEnded, .refused:
    showActivation()
default:
    showConnectMessage()
}
```

The manager is `@Observable`, so a SwiftUI view updates when the state changes.

Activate the license key that the user enters:

```swift
do {
    try await licenseManager.activate(licenseKey: licenseKey)
} catch SeatifyError.licenseRefused(let reason) {
    print("The license was refused: \(reason.rawValue)")
}
```

### Start a trial

The product needs a trial, which you set up in the Seatify dashboard.

```swift
try await licenseManager.startTrial()
```

The state becomes `trial`. `expiresAt` of the license is the end of the trial. Each device gets one trial of the product. When the trial ends, the state becomes `trialEnded`. Activate the paid license key when the user buys.

When the License API cannot be reached, `startTrial` throws, and `isTrialStartPending` becomes `true`. The manager sends the start again when the network comes back.

### Use the clients

On macOS 12 and 13 and on iOS 15 and 16, or when your application has its own license flow, use `LicenseClient`. It sends one request for each endpoint. Your application stores the license key and the license file in the Keychain.

```swift
let client = try LicenseClient(
    publishableKey: "<publishable key>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"]
)

let check = try await client.claim(licenseKey: licenseKey)
if !check.valid {
    print("The license was refused: \(check.reason?.rawValue ?? "unknown")")
}
```

A refused license is not an error. The answer has `valid` set to `false` and a `reason`. `LicenseFile.open` opens a license file from `checkOut` without a network.

### Choose the device details

The dashboard shows where your application runs. The SDK sends the platform, the version of the operating system, the processor architecture and the version of your application by default. The model of the device and the language of the user are sent only when you ask for them:

```swift
let licenseManager = try LicenseManager(
    productID: "<product id>",
    publishableKey: "<publishable key>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"],
    licenseFileAlgorithm: .encrypted,
    deviceDetails: [.platform, .application, .model, .locale]
)
```

Pass an empty set to send no details. `LicenseClient` has the same parameter.

### Check for an update

```swift
let distribution = try DistributionClient(
    productID: "<product id>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"]
)

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
let device = try? SystemDeviceIdentity().device()
let check = try await distribution.checkForUpdate(version: version, licenseKey: licenseKey, device: device)

if let artifact = check.update?.artifact {
    var request = URLRequest(url: artifact.url)
    request.setValue(licenseKey, forHTTPHeaderField: "Seatify-License-Key")
    request.setValue(device?.fingerprint, forHTTPHeaderField: "Seatify-Device-Fingerprint")
    let (fileURL, _) = try await URLSession.shared.download(for: request)

    try await distribution.verify(artifact, fileAt: fileURL)
}
```

Install the file only after `verify` returns. The SDK does not install updates.

The device is optional. The activity of the license in the dashboard then shows the device of the update check and of the download. Pass the same device that your application claims the license with.

### Errors

Every method throws a `SeatifyError`. For example, `invalidSignature` means that the answer has no valid signature. Handle such an answer as if the API could not be reached.

## Documentation

- The [Swift SDK](https://seatify.dev/docs/sdks/swift/) page on seatify.dev explains each feature, the device fingerprint and every error.
- The [reference](https://swiftpackageindex.com/getseatify/seatify-swift/documentation/seatify) on the Swift Package Index describes every type and method.
- The [Seatify documentation](https://seatify.dev/docs/) has the guides and the API reference.

## License

The Seatify Swift SDK is available under the MIT license. See [LICENSE](LICENSE).
