struct LicenseRequestBody: Encodable {
    struct DeviceBody: Encodable {
        let fingerprint: String
        let hostname: String?
        let platform: String?
        let platformVersion: String?
        let arch: String?
        let model: String?

        init(_ device: Device, details: SystemDetails?) {
            fingerprint = device.fingerprint
            hostname = device.hostname
            platform = details?.platform
            platformVersion = details?.platformVersion
            arch = details?.arch
            model = details?.model
        }

        enum CodingKeys: String, CodingKey {
            case fingerprint
            case hostname
            case platform
            case platformVersion = "platform_version"
            case arch
            case model
        }
    }

    struct AppBody: Encodable {
        let version: String?
        let build: String?
        let locale: String?

        init?(_ details: SystemDetails?) {
            guard let details, details.appVersion != nil || details.appBuild != nil || details.locale != nil else {
                return nil
            }
            version = details.appVersion
            build = details.appBuild
            locale = details.locale
        }
    }

    struct CustomerBody: Encodable {
        let externalRef: String
        let email: String?
        let firstName: String?
        let lastName: String?

        enum CodingKeys: String, CodingKey {
            case externalRef = "external_ref"
            case email
            case firstName = "first_name"
            case lastName = "last_name"
        }
    }

    struct ProcessBody: Encodable {
        let pid: String
    }

    let key: String
    let device: DeviceBody
    let customer: CustomerBody?
    let app: AppBody?
    let process: ProcessBody?

    init(key: String, device: Device, customer: Customer? = nil, details: SystemDetails? = nil, processID: String? = nil) {
        self.key = key
        self.device = DeviceBody(device, details: details)
        self.customer = customer.map {
            CustomerBody(externalRef: $0.externalRef, email: $0.email, firstName: $0.firstName, lastName: $0.lastName)
        }
        self.app = AppBody(details)
        self.process = processID.map { ProcessBody(pid: $0) }
    }
}
