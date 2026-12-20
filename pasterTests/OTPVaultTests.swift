//
//  OTPVaultTests.swift
//  pasterTests
//

import Foundation
import Testing
@testable import paster

struct OTPVaultTests {

    // MARK: RFC 6238 test vectors

    /// The RFC's seeds: "12345678901234567890" repeated to each hash's size.
    private static let sha1Seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    private static let sha256Seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA"
    private static let sha512Seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA"

    @Test("TOTP matches RFC 6238 Appendix B", arguments: [
        (59.0, "SHA1", "94287082"), (59.0, "SHA256", "46119246"), (59.0, "SHA512", "90693936"),
        (1111111109.0, "SHA1", "07081804"), (1111111109.0, "SHA256", "68084774"), (1111111109.0, "SHA512", "25091201"),
        (1234567890.0, "SHA1", "89005924"), (1234567890.0, "SHA256", "91819424"), (1234567890.0, "SHA512", "93441116"),
        (20000000000.0, "SHA1", "65353130"), (20000000000.0, "SHA256", "77737706"), (20000000000.0, "SHA512", "47863826"),
    ])
    func rfc6238(time: Double, algorithm: String, expected: String) {
        let secret = switch algorithm {
        case "SHA256": Self.sha256Seed
        case "SHA512": Self.sha512Seed
        default: Self.sha1Seed
        }
        let entry = OTPEntry(name: "test", issuer: "", secret: secret, digits: 8, period: 30, algorithm: algorithm)
        #expect(TOTP.code(for: entry, at: Date(timeIntervalSince1970: time)) == expected)
    }

    @Test("Six-digit codes keep their leading zeros")
    func leadingZeros() {
        // 07081804 at eight digits is 081804 at six.
        let entry = OTPEntry(name: "test", issuer: "", secret: Self.sha1Seed)
        #expect(TOTP.code(for: entry, at: Date(timeIntervalSince1970: 1111111109)) == "081804")
    }

    @Test("The countdown runs from the period down to one")
    func secondsRemaining() {
        let entry = OTPEntry(name: "test", issuer: "", secret: Self.sha1Seed)
        #expect(TOTP.secondsRemaining(for: entry, at: Date(timeIntervalSince1970: 0)) == 30)
        #expect(TOTP.secondsRemaining(for: entry, at: Date(timeIntervalSince1970: 29)) == 1)
        #expect(TOTP.secondsRemaining(for: entry, at: Date(timeIntervalSince1970: 59)) == 1)
    }

    @Test("Codes are grouped and masked the way authenticators print them")
    func grouping() {
        #expect(TOTP.grouped("123456") == "123 456")
        #expect(TOTP.grouped("12345678") == "1234 5678")
        #expect(TOTP.masked(digits: 6) == "••• •••")
    }

    // MARK: Setup links

    @Test("A setup link's issuer, account and parameters are read")
    func parsesLink() throws {
        let link = "otpauth://totp/Example:alice%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=Example&digits=8&period=60&algorithm=sha256"
        let entry = try #require(TOTP.parse(link))
        #expect(entry.name == "Example")
        #expect(entry.issuer == "Example")
        #expect(entry.account == "alice@example.com")
        #expect(entry.digits == 8)
        #expect(entry.period == 60)
        #expect(entry.algorithm == "SHA256")
    }

    @Test("Without an issuer parameter, the label's prefix is the issuer")
    func issuerFromLabel() throws {
        let entry = try #require(TOTP.parse("otpauth://totp/GitHub:minqian?secret=JBSWY3DPEHPK3PXP"))
        #expect(entry.issuer == "GitHub")
        #expect(entry.account == "minqian")
    }

    @Test("Links that are not usable TOTP are refused", arguments: [
        "otpauth://hotp/Example?secret=JBSWY3DPEHPK3PXP&counter=1",
        "otpauth://totp/Example?issuer=Example",
        "otpauth://totp/Example?secret=not-base32!",
        "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP&digits=4",
        "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP&algorithm=MD5",
        "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP&period=0",
        "https://example.com/?secret=JBSWY3DPEHPK3PXP",
    ])
    func refusesLink(link: String) {
        #expect(TOTP.parse(link) == nil)
    }

    @Test("Setup keys are accepted as sites print them: grouped, lower case, padded")
    func setupKeyFormatting() throws {
        let entry = try #require(TOTP.entry(name: " Work ", setupKey: "jbsw y3dp-ehpk 3pxp===="))
        #expect(entry.name == "Work")
        #expect(entry.secret == "JBSWY3DPEHPK3PXP")
        #expect(TOTP.entry(name: "", setupKey: "JBSWY3DPEHPK3PXP") == nil)
        // Shorter than RFC 4226's minimum of ten bytes: a typo, not a key.
        #expect(TOTP.entry(name: "Work", setupKey: "JBSWY3DP") == nil)
    }

    @Test("Google Authenticator exports are recognised but not parsed")
    func migrationLinks() {
        let link = "otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU"
        #expect(TOTP.isSetupLink(link))
        #expect(TOTP.isMigrationLink(link))
        #expect(TOTP.parse(link) == nil)
    }

    // MARK: Vault

    @Test("The same secret is not added twice")
    func deduplicates() throws {
        let vault = OTPVault(store: MemoryOTPStore())
        let entry = try #require(TOTP.parse("otpauth://totp/GitHub:a?secret=JBSWY3DPEHPK3PXP"))
        #expect(try vault.add(entry) == .added)
        var again = entry
        again.id = UUID()
        again.secret = "jbsw y3dp ehpk 3pxp"
        #expect(try vault.add(again) == .duplicate("GitHub"))
        #expect(vault.entries.count == 1)
    }

    @Test("Renames, reorders and removals are written to the store")
    func persists() throws {
        let store = MemoryOTPStore()
        let vault = OTPVault(store: store)
        let first = try #require(TOTP.entry(name: "One", setupKey: "JBSWY3DPEHPK3PXP"))
        let second = try #require(TOTP.entry(name: "Two", setupKey: "KRSXG5CTMVRXEZLU"))
        try vault.add(first)
        try vault.add(second)
        try vault.rename(first.id, to: "  Renamed ")
        try vault.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)

        let reopened = OTPVault(store: store)
        reopened.loadIfNeeded()
        #expect(reopened.entries.map(\.name) == ["Two", "Renamed"])

        try reopened.remove(second.id)
        let again = OTPVault(store: store)
        again.loadIfNeeded()
        #expect(again.entries.map(\.name) == ["Renamed"])
    }

    @Test("Entries stored before the account field existed still load")
    func loadsOlderEntries() throws {
        let stored = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","issuer":"Old","secret":"JBSWY3DPEHPK3PXP","digits":6,"period":30,"algorithm":"SHA1"}]"#
        let store = MemoryOTPStore()
        try store.write(Data(stored.utf8))
        let vault = OTPVault(store: store)
        vault.loadIfNeeded()
        #expect(vault.entries.first?.name == "Old")
        #expect(vault.entries.first?.account == nil)
    }

    @Test("A failed write leaves the list as it was")
    func failedWrite() throws {
        let vault = OTPVault(store: FailingStore())
        let entry = try #require(TOTP.entry(name: "One", setupKey: "JBSWY3DPEHPK3PXP"))
        #expect(throws: OTPError.self) { try vault.add(entry) }
        #expect(vault.entries.isEmpty)
    }
}

private struct FailingStore: OTPStore {
    func read() throws -> Data? { nil }
    func write(_ data: Data) throws { throw OTPError.keychain(-25308) }
}
