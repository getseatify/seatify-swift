# Examples

Each folder has one small program. The placeholders in each program, such as `<product id>`, stand for the values of your product from the Seatify dashboard. Replace them before you run the program. The embedded public key must be valid Base64, so a program with placeholders stops immediately.

The programs expect a policy that encrypts license files. For a policy with plain license files, use `.plain` instead of `.encrypted`. For a policy without offline validation, pass `nil` as `licenseFileAlgorithm`.

| Example | It shows |
| --- | --- |
| [`SwiftUIApp`](SwiftUIApp) | An application that shows a view for each state, activates a license, starts a trial, warns before the license file expires, handles Perpetual fallback and releases the license |
| [`CommandLineTool`](CommandLineTool/CommandLineTool.swift) | A command-line tool that keeps its license with the license manager, follows each change of the state and stops cleanly |
| [`ImportLicense`](ImportLicense/ImportLicense.swift) | The import of a license that an earlier version of an application stored without the license manager |
| [`LicenseClientTool`](LicenseClientTool) | A license check without the license manager, with the license and its license file in the Keychain |
| [`ConcurrentRuns`](ConcurrentRuns/ConcurrentRuns.swift) | Heartbeats, process heartbeats and the exit of a process with the license client |
| [`Updates`](Updates/Updates.swift) | An update check, a download and the verification of the downloaded file |
| [`SparkleApp`](SparkleApp) | Sparkle with the update feed of Seatify and the license key of the license manager |

The examples need macOS 14 or later, because most of them use the license manager. They are a package of their own. An application that uses the SDK does not download Sparkle.

Clone the repository, and run an example from its root folder:

```bash
swift run --package-path Examples CommandLineTool status
```

Sparkle needs an application bundle and the key `SUPublicEDKey` in `Info.plist`. Copy the files of `SparkleApp` into an application in Xcode to run them. See [Sparkle updates](https://seatify.dev/docs/guides/updaters/sparkle-updates/).
