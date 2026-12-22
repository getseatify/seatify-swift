/// The answer of ``LicenseClient/startTrial(customer:device:)``.
///
/// A running trial has a valid ``check`` and a ``licenseKey``. An ended or a suspended trial also
/// has its license key, and ``check`` gives the reason. Store the license key in both cases. The
/// vendor can extend or reinstate the trial, and a later validation then shows the trial again.
public struct TrialStart: Sendable, Equatable {
    /// The license key of the trial license. It is `nil` when the device has no trial and the start
    /// was refused.
    public let licenseKey: String?

    /// The license check of the trial license. Decide on ``LicenseCheck/valid``. When the device has
    /// no trial and the start was refused, the check has only ``LicenseCheck/valid``,
    /// ``LicenseCheck/expired`` and ``LicenseCheck/reason``.
    public let check: LicenseCheck
}

struct TrialStartRequestBody: Encodable {
    let device: LicenseRequestBody.DeviceBody
    let customer: LicenseRequestBody.CustomerBody?
    let app: LicenseRequestBody.AppBody?

    init(device: Device, customer: Customer?, details: SystemDetails) {
        self.device = LicenseRequestBody.DeviceBody(device, details: details)
        self.customer = customer.map {
            LicenseRequestBody.CustomerBody(externalRef: $0.externalRef, email: $0.email, firstName: $0.firstName, lastName: $0.lastName)
        }
        self.app = LicenseRequestBody.AppBody(details)
    }
}

struct TrialStartBody: Decodable {
    let check: LicenseCheckBody
    let key: String?

    init(from decoder: any Decoder) throws {
        check = try LicenseCheckBody(from: decoder)
        key = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .key)
    }

    enum CodingKeys: String, CodingKey {
        case key
    }
}
