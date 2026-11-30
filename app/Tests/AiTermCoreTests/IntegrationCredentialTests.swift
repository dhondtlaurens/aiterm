import Foundation
import Testing
@testable import AiTermCore

@Suite struct IntegrationCredentialTests {
    @Test(arguments: ["https://[2001:db8::1]:8443", "https://[fe80::1%25en0]:8443"])
    func ipv6OriginsSurviveTheProtectedRecordRoundTrip(address: String) throws {
        let url = try #require(URL(string: address))
        let raw = try #require(IntegrationCredential.encoded(token: "synthetic-ipv6-token", url: url))
        let record = try #require(IntegrationCredential.decode(raw))
        #expect(record.origin.matches(url))
        #expect(record.origin.description == address)
        #expect(!record.origin.matches(URL(string: address.replacingOccurrences(of: ":8443", with: ":8444"))!))
    }

    @Test(arguments: [
        "https://A.invalid", "https://a.invalid:443", "https://a.invalid./path?q=1#fragment"
    ])
    func sameOriginSpellingsShareApproval(address: String) throws {
        let origin = try #require(CredentialOrigin(URL(string: "https://a.invalid")!))
        #expect(origin.matches(URL(string: address)!))
        #expect(origin.port == 443)
        #expect(CredentialOrigin(URL(string: "http://a.invalid:80")!)?.port == 80)
    }

    @Test(arguments: ["http://a.invalid", "http://a.invalid:80"])
    func httpDefaultPortSpellingsShareApproval(address: String) throws {
        let origin = try #require(CredentialOrigin(URL(string: "http://a.invalid:80")!))
        #expect(origin.matches(URL(string: address)!))
        #expect(origin.port == 80)
    }

    @Test(arguments: [
        "https://b.invalid", "http://a.invalid", "https://a.invalid:8443"
    ])
    func hostSchemeAndEffectivePortAreAuthority(address: String) throws {
        let origin = try #require(CredentialOrigin(URL(string: "https://a.invalid")!))
        #expect(!origin.matches(URL(string: address)!))
    }

    @Test(arguments: ["file:///tmp/a", "ftp://a.invalid", "/relative", "https://.", "https://a.invalid:0", "https://a.invalid:65536"])
    func unsupportedOrInvalidOriginsCannotAuthorize(address: String) {
        #expect(URL(string: address).flatMap(CredentialOrigin.init) == nil)
    }

    @Test func protectedRecordRequiresItsOwnCompleteSupportedApproval() throws {
        let raw = try #require(IntegrationCredential.encoded(token: "  synthetic-token\n", url: URL(string: "https://a.invalid")!))
        let record = try #require(IntegrationCredential.decode(raw))
        #expect(record.token == "synthetic-token")
        #expect(record.origin.matches(URL(string: "https://a.invalid:443")!))
        let object = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        var alternatives: [[String: Any]] = []
        var changed = object; changed["version"] = 2; alternatives.append(changed)
        changed = object; changed["origin"] = nil; alternatives.append(changed)
        changed = object; changed["token"] = " \n"; alternatives.append(changed)
        changed = object; changed["origin"] = ["scheme": "https", "host": "a.invalid", "port": 0]; alternatives.append(changed)
        changed = object; changed["origin"] = ["scheme": "https", "host": "a.invalid", "port": -1]; alternatives.append(changed)
        changed = object; changed["origin"] = ["scheme": "invalid scheme!", "host": "a.invalid", "port": 443]; alternatives.append(changed)
        changed = object; changed["origin"] = ["scheme": "file", "host": "a.invalid", "port": 443]; alternatives.append(changed)
        for alternative in alternatives {
            let data = try JSONSerialization.data(withJSONObject: alternative)
            #expect(IntegrationCredential.decode(String(decoding: data, as: UTF8.self)) == nil)
        }
        #expect(IntegrationCredential.decode("synthetic-legacy-token") == nil)
        #expect(IntegrationCredential.decode("not JSON") == nil)
        #expect(IntegrationCredential.encoded(token: " \n", url: URL(string: "https://a.invalid")!) == nil)
    }
}
