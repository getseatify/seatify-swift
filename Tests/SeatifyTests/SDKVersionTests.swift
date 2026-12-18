import Testing
@testable import Seatify

@Test func sdkVersionIsASemanticVersion() {
    let parts = sdkVersion.split(separator: ".")
    #expect(parts.count == 3)
    #expect(parts.allSatisfy { Int($0) != nil })
}
