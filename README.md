# Seatify for Swift

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fgetseatify%2Fseatify-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/getseatify/seatify-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fgetseatify%2Fseatify-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/getseatify/seatify-swift)

The Seatify Swift SDK keeps the Seatify license of a macOS or iOS application valid. It also starts trials and checks for updates. Every answer from Seatify is verified against the signing keys that the application embeds.

## Requirements

- macOS 12 or later, or iOS 15 or later. iPadOS and Mac Catalyst are supported.
- The license manager needs macOS 14 or later, or iOS 17 or later.
- Xcode 16 or later.

The package has no dependencies.

## Installation

Add the package to `Package.swift`:

```swift
.package(url: "https://github.com/getseatify/seatify-swift.git", from: "0.5.0")
```

Then add the product to your target:

```swift
.product(name: "Seatify", package: "seatify-swift")
```

In Xcode, choose **File > Add Package Dependencies** and enter the same URL.

## Examples

The folder [`Examples`](Examples) has small programs that you can run: a SwiftUI application, a command-line tool, the import of a stored license, a license check without the license manager, concurrent runs, an update check and Sparkle.

## Usage

Copy the product ID and the publishable key of your product from the Seatify dashboard. Also copy the key ID and the public key of your signing key. Embed these values in your application.

The SDK has two parts:

- The [license manager](#license-manager) stores the license on the device and keeps it valid while your application runs. Most applications need only the license manager.
- The clients send one request for each endpoint. Use the [license client](#license-client) on macOS 12 and 13 and on iOS 15 and 16, or when your application has its own license flow. `DistributionClient` checks for [updates](#updates).

## License manager

`LicenseManager` stores the license key, the user and the license file in the Keychain. When the License API cannot be reached, the manager checks the stored license file.

### Create the manager

Create one manager when your application starts, and call `start()`:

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
```

The [SwiftUI application](Examples/SwiftUIApp) shows the manager in an `App`.

| Parameter | Meaning |
| --- | --- |
| `productID` | The ID of the product. The manager stores the license of each product in its own Keychain item. |
| `publishableKey` | The publishable key of the product. |
| `signingKeyID` | The key that Seatify signs the answers with. Use your newest key. |
| `signingKeys` | The public keys that your application accepts. Each key ID maps to an Ed25519 public key in Base64. After you rotate keys, keep the old key, because a license file stays signed with the key that signed it. See [Rotate signing keys](https://seatify.dev/docs/guides/signatures/rotate-signing-keys/). |
| `licenseFileAlgorithm` | `.encrypted` if the policy encrypts license files, and `.plain` if it does not. Pass `nil` if the policy does not allow [offline validation](https://seatify.dev/docs/concepts/policies/#offline-validation). The manager then checks out no license file. Use the same setting for license files in every policy of the product, the trial policy included. |
| `refreshInterval` | Optional. The number of seconds between two validations while your application runs. The default is seven days. |
| `retryInterval` | Optional. The number of seconds that the manager waits before it tries a failed validation again. The default is one hour. |
| `deviceIdentity` | Optional. The source of the device fingerprint. The default is `SystemDeviceIdentity()`. See [Device fingerprint](#device-fingerprint). |
| `deviceDetails` | Optional. The details that the manager sends about the device and your application. The default is `[.platform, .application]`. See [Device details](#device-details). |
| `keychainAccessGroup` | Optional. The Keychain access group of the stored license. The default is the access group of your application. |

The initializer throws only when a signing key is not a Base64 Ed25519 public key, or when `signingKeys` has no key with the ID `signingKeyID`.

Turn on the features of your application only after `start()` has returned. Otherwise an application that turns on its features at launch, such as a menu bar application, runs them in the state `loading`. With a valid license file, `start()` returns without a request, unless the policy requires heartbeats or counts concurrent runs. Without a valid license file, `start()` waits for the License API. With the default session, each request stops waiting after 15 seconds.

### Work in the background

From `start()` until `stop()`, the manager does this work without a call:

| Work | Time |
| --- | --- |
| It validates the license. | At each start and then after each `refreshInterval`, when a quarter of the lifetime of the license file is left, at the expiry date of the license and at the end of its grace period |
| It checks out a new license file. | With a validation, when the stored file is older than `refreshInterval`, when a quarter of its lifetime is left, or when the license has changed |
| It sends the heartbeats. | When the policy requires heartbeats |
| It spawns the process and sends process heartbeats. | When the policy counts [concurrent runs](https://seatify.dev/docs/concepts/concurrent-runs/) |
| It tries a failed validation again. | After `retryInterval`, and immediately when the network comes back |

Without a license file, the manager validates the license after each `retryInterval` of the grace period. When a check-out fails and no license file is stored, the manager also checks out a license file again after `retryInterval`.

After the error `rateLimited`, the manager waits at least `retryAfter` seconds before its next request, also when `retryInterval` is shorter. It follows a `retryAfter` for at most 24 hours.

### Show the state

Use `state` to choose what your application shows. Only `licensed` and `trial` grant access:

```swift
switch licenseManager.state {
case .licensed(let license), .trial(let license):
    unlockFeatures(license.entitlements)
case .loading:
    showProgress()
case .unlicensed, .trialEnded, .refused:
    showActivation()
case .unverified:
    showConnectMessage()
case .storageUnavailable:
    showUnlockMessage()
@unknown default:
    showActivation()
}
```

The manager is `@Observable`, so a SwiftUI view updates when the state changes. Without SwiftUI, `stateUpdates` gives the current state and then each new state:

```swift
for await state in licenseManager.stateUpdates {
    updateWindow(for: state)
}
```

| State | Meaning |
| --- | --- |
| `loading` | `start()` has not finished yet. |
| `unlicensed` | No license is stored. Ask the user for a license key, or start a trial. |
| `licensed` | The License API or a valid license file confirmed the license. |
| `trial` | The License API or a valid license file confirmed a trial that still runs. |
| `trialEnded` | The trial has ended. Ask the user to buy a license. |
| `refused` | The License API refused the license, or the license file shows that the license has expired. The reason says why. The license is the license as Seatify showed it with the refusal, such as an expired license with its expiry date. It is `nil` when the refusal has no license, such as for `licenseNotFound`. |
| `unverified` | A license is stored, but neither the License API nor a valid license file confirmed the license. The error says why. Ask the user to connect to the internet. |
| `storageUnavailable` | The Keychain cannot be read or written. The status `errSecInteractionNotAllowed` means that the device has not been unlocked since it started. Call `start()` again after the user unlocks the device. The status `errSecDecode` means that the stored license cannot be read. A new activation replaces the stored license, and `forget()` removes it. |

The license of `licensed` and `trial` has the license key, the user, the status, the expiry date, the entitlements and the limits. `verifiedAt` is the time when Seatify last confirmed the license. `licenseFileExpiresAt` is the time until which the license works without the License API.

A later version of the SDK can add a state. Add `@unknown default` to a `switch` that lists every state.

The manager stores a refusal. A later start without a network shows `refused` or `trialEnded` again, and not `unverified`. A valid answer of the License API removes the stored refusal. The refusal `processLimitReached` is not stored.

`storedLicenseKey` and `storedUser` are the license key and the user of the stored license in every state, also in `refused` and `unverified`. Show them on the license screen of your application. Both are `nil` when no license is stored and in `storageUnavailable`.

While a valid license file is stored, a validation that fails does not change the state. `lastError` is then the error of the latest validation or check-out. A signed answer clears it. Warn the user before the license file expires:

```swift
if licenseManager.lastError != nil,
   case .licensed(let license) = licenseManager.state,
   let expiry = license.licenseFileExpiresAt,
   expiry.timeIntervalSinceNow < 3 * 86_400 {
    showWarning("Connect to the internet before \(expiry.formatted()) to keep the license.")
}
```

After `refused` with the reason `processLimitReached`, the device already runs as many copies of your application as the policy allows. Ask the user to close another copy. The manager tries again when your application becomes active and after `retryInterval`.

Under a policy that requires heartbeats or counts concurrent runs, the state is also `unverified` when the License API has not confirmed the lease of the device or of the process. The state becomes `licensed` when the License API confirms the lease.

### Activate a license

Activate the license key that the user enters. Send the [license user](https://seatify.dev/docs/concepts/license-users/) if the policy binds users. See [Choose a user reference](https://seatify.dev/docs/guides/licensing/add-your-application/#choose-a-user-reference).

```swift
do {
    try await licenseManager.activate(
        licenseKey: licenseKey,
        user: LicenseUser(externalRef: userID, email: email)
    )
} catch SeatifyError.licenseRefused(let reason) {
    print("The license was refused: \(reason.rawValue)")
}
```

The manager claims the license and checks out a license file. Then it stores the license key, the user and the file, and the state becomes `licensed`. The manager ignores spaces around the key and its case. [ActivationView.swift](Examples/SwiftUIApp/ActivationView.swift) shows a message for each reason.

A failed activation does not change the state or the stored license. An activation replaces a stored license of another key without a release. Call `release()` first to free the device slot of the stored license.

After `refused` with the reason `notClaimed`, the device was released, for example from the dashboard or from another device. Activate the device again with the stored license:

```swift
if case .refused(.notClaimed, _) = licenseManager.state,
   let licenseKey = licenseManager.storedLicenseKey {
    try await licenseManager.activate(licenseKey: licenseKey, user: licenseManager.storedUser)
}
```

Version 0.2.0 named the user `customer`, such as `activate(licenseKey:customer:)`, `storedCustomer` and the type `Customer`. These names still work, and they are deprecated. Version 0.3.0 and later versions read the license that an earlier version stored.

### Import a stored license

An earlier version of your application can store a license key and a license file without the manager. Import them on the first start of the new version:

```swift
if licenseManager.state == .unlicensed {
    try await licenseManager.importLicense(
        licenseKey: oldLicense.licenseKey,
        user: oldLicense.user,
        licenseFile: oldLicense.licenseFile
    )
}
```

[ImportLicense.swift](Examples/ImportLicense/ImportLicense.swift) shows the whole move, with an activation when the import fails.

The import opens the license file and checks it. Then the manager stores the license key, the user and the file, and the state follows the file. The import needs no network. The manager validates the license right after the import. The manager must have a `licenseFileAlgorithm`.

If your application stored the latest time that it has read, pass it in `latestSeenAt`.

The import throws when the file fails a check, when the file has expired, or when the clock of the device is earlier than `latestSeenAt`. It throws `licenseRefused` with the reason `expired` when the file shows that the license has expired. It throws `licenseAlreadyStored` when the manager already stores a license. A failed import does not change the state or the stored license. Keep the old license, and activate it when the network is available.

If your application stored only the license key, activate the key. A claim from a device that already has a device slot uses the same slot.

### Start a trial

The product must have a trial. See [Trials](https://seatify.dev/docs/guides/licensing/licensing-models/#trials). Start the trial on the first start, or when the user clicks a button:

```swift
do {
    try await licenseManager.startTrial()
} catch SeatifyError.licenseRefused(.trialNotEnabled) {
    hideTrialButton()
} catch {
    showMessage("The trial cannot be started. Check the internet connection.")
}
```

The state becomes `trial`. `expiresAt` of the license is the end of the trial. Show the days that are left and a way to buy.

The start needs a network. When the License API cannot be reached, `startTrial` throws the error, and the start stays pending. `isTrialStartPending` is then `true`, and the state stays `unlicensed`. The manager sends the start again when the network comes back, when your application becomes active and after `retryInterval`. Show the user that the trial starts when the device is online.

`isTrialStartPending` becomes `false` when the trial has started or when Seatify refused the trial. An activation, an import, `release()`, `forget()` and `stop()` end a pending start. The manager does not keep a pending start after your application quits, so call `startTrial` again on the next start.

Each device gets one trial of the product. A device that starts the trial again gets the same trial license with its original end. When that trial has ended, the state becomes `trialEnded`, and the start does not throw.

When the user buys, call `activate(licenseKey:user:)` with the paid license key. The paid license replaces the trial.

`startTrial` throws `licenseRefused` with the reason `trialNotEnabled` when the product has no trial or does not allow new trials. It throws `licenseAlreadyStored` when the manager stores a license that is not a trial.

### Release or forget the license

Release the license when the user signs out or moves the license to another device:

```swift
try await licenseManager.release()
```

The device slot is then free for another device, and the state becomes `unlicensed`. A trial license cannot be released. The manager removes a stored trial without a request.

`forget()` removes the stored license without a request:

```swift
try await licenseManager.forget()
```

The state becomes `unlicensed`. The device keeps its device slot, and a later activation of the same license on this device uses the same slot. `forget()` also removes a stored license that cannot be read.

### Stop the manager

On macOS, the manager reports the end of the run when your application quits. On iOS, and in a command-line tool or an agent, call `stop()` before your application stops using the license:

```swift
await licenseManager.stop()
```

Under a policy with heartbeats, `stop()` releases the device slot and keeps the license key. The next `start()` claims the license again. Under a policy that counts concurrent runs, `stop()` reports the exit of the process. The [command-line tool](Examples/CommandLineTool/CommandLineTool.swift) also calls `stop()` after Ctrl+C.

### Perpetual fallback

Under [Perpetual fallback](https://seatify.dev/docs/guides/licensing/licensing-models/#perpetual-fallback), an expired license is `licensed`, and `expired` is `true`. The license may use only the versions that were released on or before its expiry date. Compare the release date of your build with `expiresAt`:

```swift
let releaseDate = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!

if case .licensed(let license) = licenseManager.state,
   license.expired,
   let expiresAt = license.expiresAt,
   releaseDate > expiresAt {
    showMessage("Your license does not include this version. Renew the license to use it.")
}
```

### Recommendations

- Ship a macOS application with a provisioning profile. The manager then stores the license in the data protection Keychain.
- Do not grant access in the state `unverified`. To let the user work without a network, allow offline validation in the policy. The manager then grants access from the license file.
- Set a short license file lifetime in the policy when a suspended license must stop working soon on a device that stays offline. See [Offline validation](https://seatify.dev/docs/concepts/policies/#offline-validation).
- Use a second product for Debug builds. A Debug build and a Release build with the same product, the same bundle ID and the same Keychain access group share one stored license. An activation in the Debug build then replaces the license of the Release build on the same device.

## Device fingerprint

The SDK sends the fingerprint of the device with every license request:

| Platform | Fingerprint |
| --- | --- |
| macOS | The SHA-256 of the hardware UUID of the Mac, in lower-case hex. |
| iOS | A random ID that the SDK stores in the Keychain. The ID stays when the user removes your application. The ID is not synced to other devices. |

On macOS, all your applications send the same fingerprint, so they see one device. On iOS, each application has its own Keychain. To give two applications one fingerprint, pass the same Keychain access group to both:

```swift
let licenseManager = try LicenseManager(
    productID: "<product id>",
    publishableKey: "<publishable key>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"],
    licenseFileAlgorithm: .encrypted,
    deviceIdentity: SystemDeviceIdentity(keychainAccessGroup: "<team id>.com.example.shared")
)
```

The SDK sends no hostname by default, and the dashboard then shows the device without a name. To send the computer name on macOS, pass `SystemDeviceIdentity(includesHostname: true)`. The computer name often contains the name of the user, such as "Anna's MacBook Pro". On iOS, the device never has a hostname.

If your application already sends another fingerprint, pass that value as `Device(fingerprint: fingerprint, hostname: hostname)`. A new fingerprint is a new device, and it takes another device slot. See [Devices](https://seatify.dev/docs/concepts/seats-and-devices/#devices).

`LicenseClient` takes the same `deviceIdentity` parameter.

## Device details

The SDK sends details about the device and your application. The dashboard shows them on the device. The SDK sends the details that are listed in the parameter `deviceDetails`:

| Option | Default | Details |
| --- | --- | --- |
| `.platform` | Sent | The platform, the version of the operating system and the architecture of the processor. |
| `.application` | Sent | `CFBundleShortVersionString` and `CFBundleVersion` of your application. |
| `.model` | Not sent | The model identifier of the device, such as `Mac15,3`. |
| `.locale` | Not sent | The first preferred language of the user, such as `de-DE`. |

To send all details, pass all four options:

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

To send no details, pass an empty set, `[]`. The SDK still sends its own version with each request.

The SDK sends the details with a claim, a validation, a license heartbeat, a check-out and a trial start. `LicenseClient` takes the same `deviceDetails` parameter. Your own privacy policy may have to name the details.

## License client

`LicenseClient` sends one request for each endpoint of the License API. Your application then stores the license key and the license file in the Keychain, and it runs the heartbeats itself.

```swift
let signingKeys = ["<key id>": "<public key in Base64>"]

let client = try LicenseClient(
    publishableKey: "<publishable key>",
    signingKeyID: "<key id>",
    signingKeys: signingKeys
)

let check = try await client.claim(licenseKey: licenseKey)
if !check.valid {
    print("The license was refused: \(check.reason?.rawValue ?? "unknown")")
}
```

A refused license is not an error. The answer has `valid` set to `false` and a `reason`. See [Handle the answer](https://seatify.dev/docs/guides/licensing/add-your-application/#handle-the-answer).

| Method | Purpose |
| --- | --- |
| `ping` | Checks the publishable key and the connection. |
| `claim` | Claims the license for the device and the user. Call it on the first run, after the user enters the license key. |
| `validate` | Checks the license. Call it on each start. The answer has the status of the license, its entitlements and its limits. |
| `heartbeat` | Starts the heartbeat lease of the device again. |
| `startTrial` | Starts the trial of the product, or returns the trial of the device. |
| `release` | Frees the device slot. Call it when the user signs out or moves the license to another device. `released` of the answer is `true` when Seatify removed the device binding. |
| `checkOut` | Returns a signed license file for a check without a network. |
| `spawnProcess`, `processHeartbeat`, `exitProcess` | Count the copies of your application that run on the device. |

The [license client example](Examples/LicenseClientTool) claims a license, starts a trial, validates with and without a network, and releases the license.

### Trials with the client

```swift
let start = try await client.startTrial()

if let licenseKey = start.licenseKey {
    storeLicenseKey(licenseKey)
}
```

The trial runs when `start.check.valid` is `true`. An ended or a suspended trial also has its license key. Store the key in both cases. `check.license?.trial` is `true` in every answer for a trial license. See [Start a trial](https://seatify.dev/docs/license-api/licenses/start-trial/).

### Heartbeats and concurrent runs

If `check.heartbeat?.required` is `true`, send a `heartbeat` every `check.heartbeat?.intervalSeconds` seconds while your application runs.

If the policy counts [concurrent runs](https://seatify.dev/docs/concepts/concurrent-runs/), spawn the process each time your application starts, after the validation:

```swift
let check = try await client.spawnProcess(licenseKey: licenseKey)

if !check.valid, check.reason == .processLimitReached {
    showMessage("Close another copy of the application first.")
}
```

The SDK sends the process ID from the operating system. Pass `processID` to send your own ID. Send the same ID in each process heartbeat and in the exit.

Send a `processHeartbeat` every `check.processHeartbeat?.intervalSeconds` seconds while your application runs. After `processNotSpawned`, the lease of the process has ended. Spawn the process again. A process heartbeat does not replace the license heartbeat. If the policy requires heartbeats, send both.

Call `exitProcess` when your application closes. `exited` of the answer is `true` when Seatify removed the process. The slot is then free for another copy. [ConcurrentRuns.swift](Examples/ConcurrentRuns/ConcurrentRuns.swift) shows both kinds of heartbeats and the exit.

### License files

The policy of the license must allow [offline validation](https://seatify.dev/docs/concepts/policies/#offline-validation). Check out the file while your application is online, and store the file:

```swift
let checkOut = try await client.checkOut(licenseKey: licenseKey)

if checkOut.valid, let licenseFile = checkOut.licenseFile {
    storeLicenseFile(licenseFile)
}
```

Open the file when the License API cannot be reached. `algorithm` is `.encrypted` if the policy encrypts license files, and `.plain` if it does not.

```swift
let contents = try LicenseFile.open(
    licenseFile,
    licenseKey: licenseKey,
    signingKeys: signingKeys,
    algorithm: .encrypted
)

let check = try contents.check(latestSeenAt: latestSeenAt)
storeLatestSeenAt(check.latestSeenAt)
```

`check.valid` and `check.status` give the status of the license now. `contents` has the entitlements and the limits of the license.

Store `check.latestSeenAt` after each check. Also store the `signedAt` date of each online answer when it is later. A clock that is set back then cannot make an old file valid again.

If you pass a `deviceIdentity` to the client, pass the same value to `LicenseFile.open`.

`LicenseFile.open` needs no network and no publishable key. An application for a device with no internet can open a file from the dashboard. See [Devices with no internet](https://seatify.dev/docs/guides/offline-use/devices-with-no-internet/).

## Updates

`DistributionClient` checks for updates:

```swift
let distribution = try DistributionClient(
    productID: "<product id>",
    signingKeyID: "<key id>",
    signingKeys: ["<key id>": "<public key in Base64>"]
)

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
let device = try? SystemDeviceIdentity().device()
let check = try await distribution.checkForUpdate(version: version, licenseKey: licenseKey, device: device)
```

Pass the version that your application runs. `CFBundleShortVersionString` must be a semantic version, such as `1.4.0`. The SDK sends the platform and the architecture of the running build. Leave out the license key for an `open` product. With the license manager, the license key is `license.licenseKey` of the state.

`device` is optional. The [activity](https://seatify.dev/docs/concepts/activity/) of the license then shows the device of the update check. Pass the same device that your application claims the license with. If the license manager has its own `deviceIdentity`, use that identity here too. The SDK sends the fingerprint only together with a license key. The device does not change the answer. See [Device](https://seatify.dev/docs/distribution-api/authentication/#device).

If `check.update?.artifact` is set, download the file and verify it:

```swift
guard let artifact = check.update?.artifact else { return }

var request = URLRequest(url: artifact.url)
request.setValue(licenseKey, forHTTPHeaderField: "Seatify-License-Key")
request.setValue(device?.fingerprint, forHTTPHeaderField: "Seatify-Device-Fingerprint")

let (fileURL, response) = try await URLSession.shared.download(for: request)
guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }

try await distribution.verify(artifact, fileAt: fileURL)
```

Install the file only after `verify` returns. The SDK does not install updates. [Updates.swift](Examples/Updates/Updates.swift) shows the whole check.

### Sparkle

In a macOS application, Sparkle can find, download and install updates. `appcastURL` returns the address of the Sparkle feed of the product. The method sends no request. Return the address from your updater delegate:

```swift
func feedURLString(for updater: SPUUpdater) -> String? {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    return distribution.appcastURL(version: version).absoluteString
}
```

The address names the architecture of the running build. A `universal` file serves every architecture. `appcastURL` also takes `channel`, `constraint`, `arch` and `filetype`, as `checkForUpdate` does.

A `licensed` product needs the license key for every check. Send the key in the `Seatify-License-Key` header. Sparkle sends the same headers when it downloads the file. An `open` product works without the key.

Send the key only while the state of the license manager is `licensed` or `trial`, and remove the header in every other state. The Distribution API refuses an unknown key. It also refuses a suspended license, and an expired license that does not use Perpetual fallback. It refuses these keys also for an `open` product, and the check then fails.

[Updater.swift](Examples/SparkleApp/Updater.swift) follows the state with `stateUpdates` and sets the headers. It starts the updater after the first state that is not `loading`, so the first check already has the key. In an application with SwiftUI, `withObservationTracking` can follow `state` instead.

The `Seatify-Device-Fingerprint` header is optional. It shows the device in the activity of the license. If the fingerprint cannot be read, the example leaves the header out and still sends the license key. Do not put the fingerprint in the URL.

Keep a reference to the delegate, because the updater controller does not keep it. Sparkle checks each file with your own EdDSA key, so `verify` is not needed. See [Sparkle updates](https://seatify.dev/docs/guides/updaters/sparkle-updates/).

## Errors

Every method throws a `SeatifyError`. Only an answer with a valid signature grants access.

The description of each error is written for developers. Show your users your own message for each error. A later version of the SDK can add an error, so add `@unknown default` to a `switch` that lists every error.

| Error | Cause |
| --- | --- |
| `invalidSigningKey` | An embedded signing key is not a Base64 Ed25519 public key, or `signingKeys` has no key with the ID `signingKeyID`. |
| `invalidRequest` | The API answered 400. `fields` names each field that is wrong. |
| `invalidPublishableKey` | The License API answered 401. The publishable key is missing, deleted or not valid. |
| `invalidLicenseKey` | The Distribution API answered 401. The license key is missing or not known. |
| `productNotFound` | The Distribution API answered 404. No product has the product ID of the client. |
| `rateLimited` | The API answered 429. `retryAfter` is the number of seconds to wait. |
| `unexpectedStatus` | The API answered another status, such as 500. |
| `invalidSignature` | The answer has no valid signature. Handle the answer as if the API could not be reached. |
| `clockMismatch` | Your application set `maximumClockSkew`, and the signed date of the answer is further from the clock of the device than that limit. The clock of the device is probably wrong. |
| `unreadableAnswer` | The signature is valid, but the body is not the expected JSON. |
| `network` | The request did not reach the API, or the answer did not arrive. |
| `fingerprintUnavailable` | The SDK cannot read the fingerprint. On iOS, the device has not been unlocked since it started. |
| `invalidLicenseFile` | The license file failed a check. It is changed, or it is for another license or another device. |
| `licenseFileExpired` | The license file has expired. The next check-out gives a new file. |
| `clockMovedBack` | The clock of the device is earlier than a time that your application has already read. |
| `invalidArtifact` | The downloaded file is not the file of the artifact. Delete the file. |
| `storageUnavailable` | The license manager cannot read or write the Keychain. `status` is the status of the Keychain. |
| `licenseRefused` | The License API refused the activation or the release of the license manager. `reason` says why. |
| `licenseAlreadyStored` | The license manager already stores a license. It cannot start a trial when the stored license is not a trial, and it cannot import a license. |

## Documentation

- The [examples](Examples) show each feature in a program that you can run.
- The [reference](https://swiftpackageindex.com/getseatify/seatify-swift/documentation/seatify) on the Swift Package Index describes every type and method.
- The [Seatify documentation](https://seatify.dev/docs/) has the guides and the API reference. [Verify signed responses](https://seatify.dev/docs/guides/signatures/verify-signed-responses/) explains the signatures.

## License

The Seatify Swift SDK is available under the MIT license. See [LICENSE](LICENSE).
