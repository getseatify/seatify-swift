# ``Seatify``

A macOS or iOS application uses the Seatify SDK to keep its license valid, to start trials and to check for updates.

## Overview

The SDK calls the License API and the Distribution API of Seatify. It verifies the signature of every answer before it decodes the answer. Only an answer with a valid signature can grant access.

Copy the product ID and the publishable key of your product from the Seatify dashboard. Also copy the key ID and the public key of your signing key. Embed these values in your application.

``LicenseManager`` stores the license in the Keychain and keeps it valid while the application runs:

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

if case .licensed(let license) = licenseManager.state {
    unlockFeatures(license.entitlements)
}
```

The manager needs macOS 14 or iOS 17. On earlier versions, or when the application has its own license flow, ``LicenseClient`` sends one request for each endpoint.

The [README](https://github.com/getseatify/seatify-swift#readme) on GitHub explains each feature, and the [examples](https://github.com/getseatify/seatify-swift/tree/main/Examples) show the features in small programs. The [Seatify documentation](https://seatify.dev/docs/) explains licenses, policies and releases.

## Topics

### License manager

- ``LicenseManager``
- ``LicenseManager/State``
- ``LicenseManager/License``
- ``LicenseManager/start()``
- ``LicenseManager/activate(licenseKey:user:)``
- ``LicenseManager/importLicense(licenseKey:user:licenseFile:latestSeenAt:)``
- ``LicenseManager/refresh()``
- ``LicenseManager/release()``
- ``LicenseManager/forget()``
- ``LicenseManager/stop()``
- ``LicenseManager/stateUpdates``
- ``LicenseManager/storedLicenseKey``
- ``LicenseManager/storedUser``
- ``LicenseManager/lastError``

### License API

- ``LicenseClient``
- ``Ping``

### Licenses

- ``LicenseCheck``
- ``LicenseRelease``
- ``LicenseStatus``
- ``LicenseReason``
- ``LicenseUser``

### Trials

- ``LicenseManager/startTrial(user:)``
- ``LicenseClient/startTrial(user:device:)``
- ``TrialStart``

### Concurrent runs

- ``LicenseClient/spawnProcess(licenseKey:processID:device:)``
- ``LicenseClient/processHeartbeat(licenseKey:processID:device:)``
- ``LicenseClient/exitProcess(licenseKey:processID:device:)``
- ``LicenseCheck/ProcessBinding``
- ``ProcessExit``

### Devices

- ``Device``
- ``DeviceIdentity``
- ``SystemDeviceIdentity``
- ``DeviceDetails``

### License files

- ``LicenseCheckOut``
- ``LicenseFile``
- ``LicenseFileAlgorithm``
- ``LicenseFileContents``
- ``LicenseFileCheck``
- ``ExpirationStrategy``

### Updates

- ``DistributionClient``
- ``DistributionClient/checkForUpdate(version:licenseKey:device:channel:constraint:platform:arch:filetype:)``
- ``DistributionClient/appcastURL(version:channel:constraint:arch:filetype:)``
- ``UpdateCheck``
- ``Artifact``
- ``Platform``
- ``Architecture``
- ``ReleaseChannel``

### Errors

- ``SeatifyError``
