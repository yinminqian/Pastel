//
//  OTPVault.swift
//  paster
//
//  Verification codes: TOTP accounts kept in the Keychain, and the six-digit
//  codes they produce. Nothing here touches the clipboard history — a setup
//  secret is exactly the kind of thing `ClipboardPrivacy` exists to keep out.
//

import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import Security
import Vision

/// One account, as an authenticator's setup QR code describes it.
nonisolated struct OTPEntry: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    /// What the user calls it. Starts as the issuer — "GitHub" — and can be
    /// renamed in Settings.
    var name: String
    var issuer: String
    /// The account at the issuer, usually an email address. Optional because
    /// the first entries were stored before it existed.
    var account: String?
    /// Base32, as the setup link carries it.
    var secret: String
    var digits = 6
    var period = 30
    var algorithm = "SHA1"

    /// The account, when it says something the name does not.
    var subtitle: String? {
        if let account, !account.isEmpty, account != name { return account }
        if !issuer.isEmpty, issuer != name { return issuer }
        return nil
    }
}

// MARK: - TOTP

/// RFC 6238, and the `otpauth://` setup links that carry its parameters.
/// Pure functions, so the tests can check them against the RFC's vectors.
nonisolated enum TOTP {
    /// The code for `date`, zero-padded to the entry's length. Nil only for an
    /// entry whose secret does not decode, which `parse` never produces.
    static func code(for entry: OTPEntry, at date: Date) -> String? {
        guard let key = decodeBase32(entry.secret), entry.period > 0 else { return nil }
        var counter = UInt64(max(0, date.timeIntervalSince1970) / Double(entry.period)).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let symmetric = SymmetricKey(data: key)
        let digest: Data = switch entry.algorithm {
        case "SHA256": Data(HMAC<SHA256>.authenticationCode(for: message, using: symmetric))
        case "SHA512": Data(HMAC<SHA512>.authenticationCode(for: message, using: symmetric))
        default: Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: symmetric))
        }
        let offset = Int(digest[digest.count - 1] & 0x0f)
        let binary = (UInt32(digest[offset] & 0x7f) << 24)
            | (UInt32(digest[offset + 1]) << 16)
            | (UInt32(digest[offset + 2]) << 8)
            | UInt32(digest[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0 ..< entry.digits { modulus *= 10 }
        let value = String(binary % modulus)
        return String(repeating: "0", count: max(0, entry.digits - value.count)) + value
    }

    /// Whole seconds until the code changes, 1 through the period.
    static func secondsRemaining(for entry: OTPEntry, at date: Date) -> Int {
        let period = max(entry.period, 1)
        let elapsed = Int(max(0, date.timeIntervalSince1970)) % period
        return period - elapsed
    }

    /// "123 456", "1234 5678": the way authenticator apps print a code, so it
    /// can be read off the screen in two glances.
    static func grouped(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let split = code.index(code.startIndex, offsetBy: code.count / 2)
        return String(code[..<split]) + " " + String(code[split...])
    }

    /// What a hidden code shows: as many dots as it has digits, grouped the
    /// same way, so nothing moves when it is revealed.
    static func masked(digits: Int) -> String {
        grouped(String(repeating: "•", count: digits))
    }

    /// An authenticator setup link of any kind, including the Google
    /// Authenticator export that `parse` does not read.
    static func isSetupLink(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24).lowercased()
        return head.hasPrefix("otpauth://") || head.hasPrefix("otpauth-migration://")
    }

    static func isMigrationLink(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("otpauth-migration://")
    }

    /// An `otpauth://totp/Issuer:account?secret=…&issuer=…` link, or nil if it
    /// is anything else — HOTP included: a counter-based code would need the
    /// counter kept in step with the server, which a clipboard tool should not
    /// pretend to do.
    static func parse(_ text: String) -> OTPEntry? {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "otpauth",
              components.host?.lowercased() == "totp"
        else { return nil }
        var parameters: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value { parameters[item.name.lowercased()] = value }
        }
        guard let secret = parameters["secret"].map(normalizedSecret),
              decodeBase32(secret) != nil
        else { return nil }

        // The label is "Issuer:account", or just "account". `path` is already
        // percent-decoded.
        let label = String(components.path.drop(while: { $0 == "/" }))
        let parts = label.split(separator: ":", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let labelIssuer = parts.count == 2 ? parts[0] : ""
        let account = parts.last ?? ""
        let issuer = (parameters["issuer"] ?? labelIssuer).trimmingCharacters(in: .whitespaces)

        let digits = Int(parameters["digits"] ?? "6") ?? 0
        let period = Int(parameters["period"] ?? "30") ?? 0
        let algorithm = (parameters["algorithm"] ?? "SHA1").uppercased()
        guard (6 ... 8).contains(digits),
              (1 ... 300).contains(period),
              ["SHA1", "SHA256", "SHA512"].contains(algorithm)
        else { return nil }

        let name = issuer.isEmpty ? (account.isEmpty ? String(localized: "Account") : account) : issuer
        return OTPEntry(name: name, issuer: issuer, account: account.isEmpty ? nil : account,
                        secret: secret, digits: digits, period: period, algorithm: algorithm)
    }

    /// A setup key typed in by hand — what a site offers under "can't scan
    /// the code?". Always the defaults every such site uses.
    static func entry(name: String, setupKey: String) -> OTPEntry? {
        let secret = normalizedSecret(setupKey)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, decodeBase32(secret) != nil else { return nil }
        return OTPEntry(name: trimmedName, issuer: "", secret: secret)
    }

    /// Upper case, without the spaces, dashes and padding sites print keys with.
    static func normalizedSecret(_ value: String) -> String {
        value.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
    }

    static func decodeBase32(_ value: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer: UInt64 = 0
        var bits = 0
        var output = [UInt8]()
        for character in normalizedSecret(value) {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt64(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt64(bits)) & 0xff))
            }
        }
        // Ten bytes is the shortest secret RFC 4226 allows; anything shorter
        // is a typo, not a key.
        return output.count >= 10 ? Data(output) : nil
    }

    // MARK: QR codes

    /// Every QR payload in a picture, in the order Vision found them.
    static func qrPayloads(in image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    static func qrPayloads(inImageAt url: URL) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(url: url).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}

// MARK: - Storage

/// Where the entries are kept. The Keychain in the app; memory in the tests
/// and in a Debug build's demo mode, so neither touches the real one.
protocol OTPStore {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

enum OTPError: Error, Equatable {
    case keychain(OSStatus)
}

/// One generic-password item holding every entry as JSON. Only on this Mac,
/// and only while it is unlocked: a verification code is a second factor,
/// and a second factor that syncs to every device stops being one.
struct KeychainOTPStore: OTPStore {
    var service = "com.minqian.paster.otp-vault"
    var account = "entries-v1"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() throws -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OTPError.keychain(status) }
        return result as? Data
    }

    func write(_ data: Data) throws {
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw OTPError.keychain(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "paster verification codes"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw OTPError.keychain(status) }
    }
}

final class MemoryOTPStore: OTPStore {
    private var data: Data?

    init(entries: [OTPEntry] = []) {
        data = entries.isEmpty ? nil : try? JSONEncoder().encode(entries)
    }

    func read() throws -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
}

// MARK: - Vault

/// The entries, and whether the codes may be shown.
///
/// One instance, owned by the app delegate and shared by the panel and
/// Settings, so an account added in one is in the other at once.
///
/// Read from the Keychain on first use rather than at launch: the panel's
/// first summon should not wait on — or prompt for — a Keychain read for a
/// feature most people never open.
@MainActor
@Observable
final class OTPVault {
    private(set) var entries: [OTPEntry] = []
    /// Why the Keychain could not be read, if it could not. Shown rather than
    /// passed off as an empty list.
    private(set) var loadError: OTPError?
    /// Whether Touch ID has been passed since the panel opened, so codes may
    /// be pasted or revealed without asking again. Set by `unlock`, cleared by
    /// `lock`, which the panel calls every time it goes away. Which codes are
    /// actually on show is the panel's to say.
    private(set) var isUnlocked = false

    @ObservationIgnored private let store: OTPStore
    @ObservationIgnored private var hasLoaded = false

    init(store: OTPStore = KeychainOTPStore()) {
        self.store = store
    }

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        do {
            if let data = try store.read() {
                entries = try JSONDecoder().decode([OTPEntry].self, from: data)
            }
            hasLoaded = true
            loadError = nil
        } catch let error as OTPError {
            // Left unloaded, so the next look tries again — a Keychain that
            // was locked a moment ago may not be now.
            loadError = error
        } catch {
            hasLoaded = true
        }
    }

    enum AddResult: Equatable {
        case added
        /// The same secret is already there, under this name.
        case duplicate(String)
    }

    /// Appends the entry unless its secret is already stored: scanning the
    /// same QR code twice must not leave two identical accounts.
    @discardableResult
    func add(_ entry: OTPEntry) throws -> AddResult {
        loadIfNeeded()
        if let existing = entries.first(where: {
            TOTP.normalizedSecret($0.secret) == TOTP.normalizedSecret(entry.secret)
        }) {
            return .duplicate(existing.name)
        }
        try commit(entries + [entry])
        return .added
    }

    func rename(_ id: UUID, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var updated = entries
        updated[index].name = trimmed
        try commit(updated)
    }

    func remove(_ id: UUID) throws {
        try commit(entries.filter { $0.id != id })
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        // By hand: `Array.move(fromOffsets:toOffset:)` is SwiftUI's, and the
        // model has no business importing it.
        let moving = source.sorted().map { entries[$0] }
        var updated = entries.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = destination - source.filter { $0 < destination }.count
        updated.insert(contentsOf: moving, at: min(max(insertion, 0), updated.count))
        try commit(updated)
    }

    /// Writes first and only then shows the change, so a failed write never
    /// leaves the list claiming something the Keychain does not hold.
    private func commit(_ updated: [OTPEntry]) throws {
        try store.write(try JSONEncoder().encode(updated))
        entries = updated
    }

    // MARK: Lock

    /// Asks for Touch ID, or the login password where there is none — not
    /// biometrics alone, which would lock out every Mac without a sensor and
    /// every MacBook closed on a desk.
    func unlock(reason: String) async -> Bool {
        if isUnlocked { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        // The async form, not the reply block: a block written here is
        // main-actor isolated, and LocalAuthentication calls it on a queue of
        // its own — which Swift 6 stops with a trap.
        let granted = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                         localizedReason: reason)) ?? false
        isUnlocked = granted
        return granted
    }

    func lock() {
        isUnlocked = false
    }

    #if DEBUG
    /// A Debug build launched with `-DemoCodes YES` shows made-up accounts
    /// from memory, already unlocked, so the Codes tab can be tried without a
    /// real Keychain or a Touch ID prompt.
    static var demoRequested: Bool {
        UserDefaults.standard.bool(forKey: "DemoCodes")
    }

    static func demo() -> OTPVault {
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let vault = OTPVault(store: MemoryOTPStore(entries: [
            OTPEntry(name: "GitHub", issuer: "GitHub", account: "minqian", secret: secret),
            OTPEntry(name: "Google", issuer: "Google", account: "minqian@example.com",
                     secret: "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"),
            OTPEntry(name: "Cloudflare", issuer: "Cloudflare", account: "ops@example.com",
                     secret: "KRSXG5CTMVRXEZLUKRSXG5CTMVRXEZLU"),
            OTPEntry(name: "AWS", issuer: "Amazon Web Services", account: "root", secret: secret,
                     digits: 8),
        ]))
        vault.loadIfNeeded()
        vault.isUnlocked = true
        return vault
    }
    #endif
}
