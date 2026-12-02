import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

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

    /// One host typed three ways: percent-encoded, in Unicode, and as its punycode. Foundation reads the first as
    /// decoded Unicode and the other two as punycode, so each spelling must save a record that loads and that matches
    /// the other two.
    static let internationalSpellings = [
        "https://b%C3%BCcher.invalid", "https://bücher.invalid", "https://xn--bcher-kva.invalid",
        "https://B%C3%9Ccher.invalid.", "https://XN--BCHER-KVA.invalid:443/path"
    ]

    @Test(arguments: internationalSpellings)
    func everySpellingOfAnInternationalHostSavesALoadableRecordThatMatchesTheOthers(address: String) throws {
        let url = try #require(URL(string: address))
        let raw = try #require(IntegrationCredential.encoded(token: "synthetic-idn-token", url: url))
        let record = try #require(IntegrationCredential.decode(raw), "the saved record loads")
        #expect(record.origin.host == "xn--bcher-kva.invalid")
        #expect(record.origin.description == "https://xn--bcher-kva.invalid")
        for other in Self.internationalSpellings {
            #expect(record.origin.matches(URL(string: other)!), "\(address) matches \(other)")
            #expect(url.isSameOrigin(as: URL(string: other)!))
        }
        #expect(!record.origin.matches(URL(string: "https://bucher.invalid")!))
        #expect(!record.origin.matches(URL(string: "https://xn--bcher-kva.invalid:8443")!))
    }

    /// Records saved before hosts had one spelling, from an ASCII or a Unicode-typed host, were already stored in
    /// ASCII; they still load and match.
    @Test(arguments: [("https://a.invalid", "a.invalid"), ("https://xn--bcher-kva.invalid", "xn--bcher-kva.invalid")])
    func recordsSavedWithAnASCIIHostStillLoad(address: String, host: String) throws {
        let raw = #"{"origin":{"host":"\#(host)","port":443,"scheme":"https"},"token":"synthetic-token","version":1}"#
        let record = try #require(IntegrationCredential.decode(raw))
        #expect(record.origin == CredentialOrigin(URL(string: address)!))
        #expect(record.origin.matches(URL(string: address)!))
    }

    /// The legacy-key reuse path: a key confirmed for a percent-encoded host, saved, stays current and loads.
    @Test func aConfirmedLegacyKeySavedForAPercentEncodedHostStaysCurrent() throws {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let host = try #require(URL(string: "https://b%C3%BCcher.invalid"))
        let raw = "synthetic-legacy-token", origin = try #require(CredentialOrigin(host))
        guard case .current(let key) = ApprovedSavedKey.approve(.value(raw), fingerprint: SavedKeyFingerprint(raw), origin: origin) else {
            Issue.record("the same bytes approve"); return
        }
        #expect(GitLabSettings.save(GitLabConfig(hostURL: host, token: key.token), store: store, defaults: defaults))
        #expect(key.check(store.read("gitlab.token")) == .current(key), "Save of this approval keeps it current")
        let setup = GitLabSettings.loadForSettings(store: store, defaults: defaults)
        #expect(setup.state == .ready)
        #expect(setup.config?.token == raw)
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

    private static let origin = CredentialOrigin(URL(string: "https://a.invalid")!)!

    @Test func aLegacyValueIsIdentifiedByItsExactBytesWithoutItsToken() throws {
        let raw = "  synthetic-legacy-token\n"
        let fingerprint = SavedKeyFingerprint(raw)
        #expect(fingerprint == SavedKeyFingerprint(raw))
        #expect(fingerprint != SavedKeyFingerprint("synthetic-legacy-token"), "whitespace is part of the stored bytes")
        #expect(fingerprint != SavedKeyFingerprint("synthetic-other-token"))
        var dumped = ""
        dump(fingerprint, to: &dumped)
        for text in [String(describing: fingerprint), String(reflecting: fingerprint), dumped] {
            #expect(!text.contains("synthetic"))
        }
    }

    @Test func confirmationApprovesOnlyTheSameTokenOnlyBytes() throws {
        let raw = "  synthetic-legacy-token\n", fingerprint = SavedKeyFingerprint(raw)
        guard case .current(let key) = ApprovedSavedKey.approve(.value(raw), fingerprint: fingerprint, origin: Self.origin) else {
            Issue.record("the same bytes approve"); return
        }
        #expect(key.token == "synthetic-legacy-token")
        #expect(key.origin == Self.origin)
        let record = try #require(IntegrationCredential.encoded(token: "synthetic-legacy-token", url: URL(string: "https://a.invalid")!))
        for changed in ["synthetic-legacy-token", "synthetic-other-token", record, "{}", " \n"] {
            #expect(ApprovedSavedKey.approve(.value(changed), fingerprint: SavedKeyFingerprint(raw), origin: Self.origin) == .changed)
        }
        // A record-shaped or blank value never becomes a legacy key, even with its own fingerprint.
        for unusable in [record, "{}", " \n"] {
            #expect(ApprovedSavedKey.approve(.value(unusable), fingerprint: SavedKeyFingerprint(unusable), origin: Self.origin) == .changed)
        }
        #expect(ApprovedSavedKey.approve(.missing, fingerprint: fingerprint, origin: Self.origin) == .changed)
        #expect(ApprovedSavedKey.approve(.unavailable, fingerprint: fingerprint, origin: Self.origin) == .unavailable)
    }

    @Test func anApprovalStaysCurrentOnlyForItsBytesOrTheRecordItsSaveWrote() throws {
        let raw = "synthetic-legacy-token"
        guard case .current(let key) = ApprovedSavedKey.approve(.value(raw), fingerprint: SavedKeyFingerprint(raw), origin: Self.origin) else {
            Issue.record("the same bytes approve"); return
        }
        #expect(key.check(.value(raw)) == .current(key))
        let saved = try #require(IntegrationCredential.encoded(token: raw, url: URL(string: "https://A.invalid:443/path")!))
        #expect(key.check(.value(saved)) == .current(key), "Save of this approval keeps it current")
        let elsewhere = try #require(IntegrationCredential.encoded(token: raw, url: URL(string: "https://b.invalid")!))
        let rotated = try #require(IntegrationCredential.encoded(token: "synthetic-rotated", url: URL(string: "https://a.invalid")!))
        for changed in [elsewhere, rotated, "synthetic-other-token", " synthetic-legacy-token"] {
            #expect(key.check(.value(changed)) == .changed)
        }
        #expect(key.check(.missing) == .changed)
        #expect(key.check(.unavailable) == .unavailable)
        var dumped = ""
        dump(key, to: &dumped)
        for text in [String(describing: key), String(reflecting: key), dumped, String(describing: SavedKeyCheck.current(key))] {
            #expect(!text.contains(raw))
        }
    }

    @Test func settingsStateCarriesALegacyFingerprintAndNeverItsToken() {
        let store = MemorySecretStore()
        let read = { IntegrationSetup<String>.read(key: "k", address: "https://a.invalid", store: store) { _, token in token } }
        store.set("k", "  synthetic-legacy-token\n")
        #expect(read().state == .legacy(SavedKeyFingerprint("  synthetic-legacy-token\n")))
        #expect(read().config == nil)
        store.set("k", " \n")
        #expect(read().state == .invalid, "a blank value is not a reusable key")
        store.set("k", "{\"version\":2}")
        #expect(read().state == .invalid)
    }
}
