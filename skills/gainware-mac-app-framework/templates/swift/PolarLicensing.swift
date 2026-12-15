// PolarLicensing.swift: Polar.sh license keys for a Mac app. No SDK, no
// server of your own, no secret in the binary.
// Gainware Frameworks (public domain, Unlicense).
//
// Polar's customer-portal license-key endpoints are public: the license key
// itself plus your PUBLIC organization id authenticate each call.
//   POST {api}/v1/customer-portal/license-keys/validate
//   POST {api}/v1/customer-portal/license-keys/activate
//   POST {api}/v1/customer-portal/license-keys/deactivate
//
// Config comes from Info.plist (PolarOrganizationID, PolarCheckoutURL,
// PolarPortalURL, PolarAcceptedBenefitIDs, PolarEnvironment). With no org id
// or no checkout URL, the gate is OFF: it fails open, so a build made before
// the store exists never locks anyone out.
//
// Rules this file implements (each one came from a real support case):
//   * Only a definite answer from Polar (revoked, expired, seat released, key
//     not found) removes a license. Offline, timeouts, 5xx, 429, 403, captive
//     portal pages and unparseable bodies NEVER do.
//   * An activated Mac keeps working offline for `offlineGrace` (30 days).
//   * A key's own expiry gets 72 h of grace. Polar itself answers "expired"
//     the moment a key expires, so the grace is applied here, from the
//     expiry date stored at the last successful check.
//   * Setting the clock back never extends the offline grace.
//   * Losing a license takes effect at the NEXT launch, never mid-session.
//   * Validate before activating: a wrong or mistyped key never burns a seat.
//   * Polar issues upper-case keys and matches case-sensitively: a key typed
//     in lower case is retried once upper-cased.
//   * Activating again with the stored key reuses this Mac's seat.
//   * Storage is UserDefaults (or a file for plugins), NOT the Keychain. A
//     Keychain item is bound to the code signature that wrote it, so a
//     differently signed build (debug vs release) prompts for the login
//     password on every launch. The key is the customer's purchase, not a
//     system secret; Polar's seat limit is the real enforcement.
//
// Use:
//   @StateObject var license = LicenseManager()
//   .task { await license.launch() }          // runs once per app run, even if
//                                             // every new window calls it
//   if license.isUnlocked { MainView() } else { LicenseView(license: license) }

import Combine
import Foundation
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Config

struct PolarConfig: Sendable {
    var organizationID: String
    var checkoutURL: URL?
    var portalURL: URL?
    /// Benefit ids (lower-cased) whose keys unlock THIS app. Empty = any key
    /// from the organization. Set it when you sell more than one product.
    var acceptedBenefitIDs: Set<String>
    var sandbox: Bool
    var appName: String
    var appVersion: String

    var isConfigured: Bool { !organizationID.isEmpty && checkoutURL != nil }
    var apiBase: URL {
        URL(string: sandbox ? "https://sandbox-api.polar.sh" : "https://api.polar.sh")!
            .appendingPathComponent("v1/customer-portal/license-keys")
    }

    static func fromInfoPlist(_ bundle: Bundle = .main) -> PolarConfig {
        func s(_ k: String) -> String {
            ((bundle.object(forInfoDictionaryKey: k) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func url(_ k: String) -> URL? { s(k).isEmpty ? nil : URL(string: s(k)) }
        let ids = s("PolarAcceptedBenefitIDs").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { UUID(uuidString: $0) != nil }
        return PolarConfig(
            organizationID: s("PolarOrganizationID"),
            checkoutURL: url("PolarCheckoutURL"),
            portalURL: url("PolarPortalURL"),
            acceptedBenefitIDs: Set(ids),
            sandbox: s("PolarEnvironment").lowercased() == "sandbox",
            appName: (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "App",
            appVersion: (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0")
    }
}

// MARK: - Verdicts

struct LicenseDetails: Equatable, Sendable {
    var benefitID: String
    var expiresAt: Date?
    var email: String?
}

enum InvalidReason: Equatable, Sendable {
    case notFound, revoked, expired, seatReleased, wrongProduct, other(String)

    var message: String {
        switch self {
        case .notFound: return "That license key wasn't found. Check it for typos."
        case .revoked: return "This license is no longer active."
        case .expired: return "This license has expired."
        case .seatReleased: return "This Mac's activation was released. Enter your key to activate it again."
        case .wrongProduct: return "That license key is for a different product."
        case .other(let m): return m
        }
    }
}

enum Verdict: Equatable, Sendable {
    case valid(LicenseDetails)
    case invalid(InvalidReason)   // Polar said no: may remove a stored license
    case unknown(String)          // the world is broken: never grants, never removes
}

enum PolarVerdicts {
    static let expiryGrace: TimeInterval = 72 * 3600

    /// Classify one validate answer. `sentActivationID`: whether the request
    /// carried an activation id (then "not found" may mean "seat released",
    /// which the caller confirms by validating once more without it).
    static func verdict(status: Int, body: Data?, sentActivationID: Bool, now: Date = Date()) -> (Verdict, needsRecheck: Bool) {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if (200..<300).contains(status) {
            guard let json else { return (.unknown("Unreadable answer from the license server."), false) }
            return (classify(json, now: now), false)
        }
        if status == 404, (json?["error"] as? String) == "ResourceNotFound" {
            let detail = ((json?["detail"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if detail == "License key is no longer active." { return (.invalid(.revoked), false) }
            if detail == "License key has expired." { return (.invalid(.expired), false) }
            if isNotFound(detail) {
                return sentActivationID ? (.unknown("recheck"), true) : (.invalid(.notFound), false)
            }
            return (.invalid(.other(detail)), false)
        }
        // 404 without Polar's error shape (captive portal, removed API version),
        // 403, 429, 5xx, anything else: not a verdict about the key.
        return (.unknown("The license server couldn't be reached (HTTP \(status))."), false)
    }

    static func classify(_ json: [String: Any], now: Date = Date()) -> Verdict {
        guard let status = json["status"] as? String, let benefit = json["benefit_id"] as? String else {
            return .unknown("Incomplete answer from the license server.")
        }
        guard status == "granted" else { return .invalid(.revoked) }
        var expires: Date?
        if let raw = json["expires_at"], !(raw is NSNull) {
            // Present but unreadable: it might be in the past. Never grant on it.
            guard let s = raw as? String, let d = parseDate(s) else { return .unknown("Unreadable expiry date.") }
            expires = d
            if now >= d.addingTimeInterval(expiryGrace) { return .invalid(.expired) }
        }
        let email = (json["customer"] as? [String: Any])?["email"] as? String
        return .valid(LicenseDetails(benefitID: benefit.lowercased(), expiresAt: expires, email: email))
    }

    static func isNotFound(_ detail: String) -> Bool {
        let d = detail.trimmingCharacters(in: CharacterSet(charactersIn: ". \n\t")).lowercased()
        return d.isEmpty || d == "not found"
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: - HTTP client

struct PolarLicenseClient: Sendable {
    let config: PolarConfig
    var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 20
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    struct Response: Sendable { let status: Int; let body: Data? }

    func post(_ endpoint: String, _ body: [String: Any]) async -> Response? {
        var req = URLRequest(url: config.apiBase.appendingPathComponent(endpoint))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // Polar is behind Cloudflare, which blocks some default user agents.
        req.setValue("\(config.appName.replacingOccurrences(of: " ", with: ""))/\(config.appVersion) (macOS)",
                     forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        return Response(status: http.statusCode, body: data)
    }

    func validate(key: String, activationID: String?) async -> Verdict {
        var body: [String: Any] = ["key": key, "organization_id": config.organizationID]
        if let activationID { body["activation_id"] = activationID }
        guard let r = await post("validate", body) else { return .unknown("offline") }
        let (v, recheck) = PolarVerdicts.verdict(status: r.status, body: r.body, sentActivationID: activationID != nil)
        guard recheck else { return v }
        // The key exists but this activation doesn't: the seat was released
        // (from the customer portal, or another app on this Mac).
        switch await validate(key: key, activationID: nil) {
        case .valid: return .invalid(.seatReleased)
        case .invalid(let reason): return .invalid(reason)
        case .unknown(let m): return .unknown(m)
        }
    }

    enum ActivateResult: Sendable { case activated(id: String, details: LicenseDetails), failed(String) }

    func activate(key: String, label: String) async -> ActivateResult {
        let body: [String: Any] = ["key": key, "organization_id": config.organizationID, "label": label,
                                   "meta": ["app": config.appName, "app_version": config.appVersion]]
        guard let r = await post("activate", body) else {
            return .failed("Couldn't reach the license server. Is this Mac online?")
        }
        let json = r.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if (200..<300).contains(r.status), let id = json?["id"] as? String {
            let lk = json?["license_key"] as? [String: Any] ?? [:]
            if case .valid(let d) = PolarVerdicts.classify(lk) { return .activated(id: id, details: d) }
            return .activated(id: id, details: LicenseDetails(benefitID: ((lk["benefit_id"] as? String) ?? "").lowercased()))
        }
        let detail = (json?["detail"] as? String) ?? ""
        if r.status == 403, detail.lowercased().contains("limit") {
            return .failed("Every seat on this license is in use. Free one in the customer portal, or use Deactivate This Mac on the computer you're replacing.")
        }
        if r.status == 404 { return .failed(InvalidReason.notFound.message) }
        return .failed(detail.isEmpty ? "The license server refused the activation (HTTP \(r.status))." : detail)
    }

    /// true = the seat is free (2xx, or Polar says it doesn't exist any more).
    func deactivate(key: String, activationID: String) async -> Bool? {
        guard let r = await post("deactivate", ["key": key, "organization_id": config.organizationID,
                                                "activation_id": activationID]) else { return nil }
        if (200..<300).contains(r.status) { return true }
        let json = r.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if r.status == 404, (json?["error"] as? String) == "ResourceNotFound",
           PolarVerdicts.isNotFound((json?["detail"] as? String) ?? "") { return true }
        return false
    }
}

// MARK: - Storage

struct StoredLicense: Codable, Equatable, Sendable {
    var key: String
    var activationID: String
    var benefitID: String
    var email: String?
    var label: String
    var sandbox: Bool
    var activatedAt: Date
    var lastValidatedAt: Date
    var expiresAt: Date?
}

protocol LicenseStorage: Sendable {
    func load() -> StoredLicense?
    func save(_ license: StoredLicense)
    func clear()
    /// Why the last license was removed ("This license is no longer active."),
    /// kept so the next launch can say it. nil clears it.
    func saveLostMessage(_ message: String?)
    func lostMessage() -> String?
}

/// Apps: the app's own preferences.
struct DefaultsLicenseStorage: LicenseStorage {
    var key = "PolarLicense.v1"
    func load() -> StoredLicense? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(StoredLicense.self, from: $0) }
    }
    func save(_ license: StoredLicense) {
        UserDefaults.standard.set(try? JSONEncoder().encode(license), forKey: key)
    }
    func clear() { UserDefaults.standard.removeObject(forKey: key) }
    func saveLostMessage(_ message: String?) { UserDefaults.standard.set(message, forKey: key + ".lost") }
    func lostMessage() -> String? { UserDefaults.standard.string(forKey: key + ".lost") }
}

/// Plugins, or an app + plugin sharing one license: a JSON file (0600) in
/// ~/Library/Application Support/<folder>/license.json. A plugin can't use
/// UserDefaults.standard: that is the HOST's preferences, not yours.
struct FileLicenseStorage: LicenseStorage {
    let url: URL
    init(folder: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        url = base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("license.json")
    }
    func load() -> StoredLicense? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(StoredLicense.self, from: $0) }
    }
    func save(_ license: StoredLicense) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(license) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func clear() { try? FileManager.default.removeItem(at: url) }
    private var lostURL: URL { url.deletingLastPathComponent().appendingPathComponent("license-lost.txt") }
    func saveLostMessage(_ message: String?) {
        if let message { try? Data(message.utf8).write(to: lostURL, options: .atomic) }
        else { try? FileManager.default.removeItem(at: lostURL) }
    }
    func lostMessage() -> String? { try? String(contentsOf: lostURL, encoding: .utf8) }
}

// MARK: - Manager (drives the UI)

@MainActor
final class LicenseManager: ObservableObject {
    enum State: Equatable {
        case off                     // gate not enforced (unconfigured / debug build)
        case checking
        case licensed(StoredLicense)
        case unlicensed(String)      // message to show (may be empty)
    }

    @Published private(set) var state: State = .checking
    /// Set when a license was lost while this run is unlocked: shown as a
    /// notice, applied at the next launch.
    @Published private(set) var notice: String?

    let config: PolarConfig
    let client: PolarLicenseClient
    let storage: LicenseStorage
    var offlineGrace: TimeInterval = 30 * 86_400
    var now: () -> Date = { Date() }
    private var launched = false
    private var activating = false

    var isUnlocked: Bool {
        switch state { case .off, .licensed: return true; default: return false }
    }
    var storedLicense: StoredLicense? { if case .licensed(let l) = state { return l } else { return nil } }

    init(config customConfig: PolarConfig? = nil, storage customStorage: LicenseStorage? = nil) {
        let config = customConfig ?? .fromInfoPlist()
        self.config = config
        self.client = PolarLicenseClient(config: config)
        self.storage = customStorage ?? DefaultsLicenseStorage()
    }

    /// Off in DEBUG builds unless GMF_LICENSE_FORCE=1; off whenever the store
    /// isn't configured (fails open).
    var gateEnforced: Bool {
        guard config.isConfigured else { return false }
        #if DEBUG
        return ProcessInfo.processInfo.environment["GMF_LICENSE_FORCE"] == "1"
        #else
        return true
        #endif
    }

    /// Call at launch. Only the first call does anything: a `.task` on the
    /// window content runs again for every new window, and re-reading storage
    /// after a license was lost this session would lock the app mid-session.
    func launch() async {
        guard !launched else { return }
        launched = true
        guard gateEnforced else { state = .off; return }
        guard let stored = storage.load(), stored.sandbox == config.sandbox else {
            state = .unlicensed(storage.lostMessage() ?? ""); return
        }
        // Optimistic: a recently checked license unlocks at once and is
        // re-checked in the background, so returning users never wait.
        state = withinGrace(stored) ? .licensed(stored) : .checking
        await revalidate(stored)
    }

    /// Checked recently enough to work offline, and not past its own expiry
    /// grace. A last check "in the future" means the clock was set back: stale.
    private func withinGrace(_ stored: StoredLicense) -> Bool {
        let elapsed = now().timeIntervalSince(stored.lastValidatedAt)
        guard elapsed >= -3600, elapsed < offlineGrace else { return false }   // an hour of clock skew is fine
        if let e = stored.expiresAt, now() >= e.addingTimeInterval(PolarVerdicts.expiryGrace) { return false }
        return true
    }

    private func revalidate(_ stored: StoredLicense) async {
        let verdict = await client.validate(key: stored.key, activationID: stored.activationID)
        // The user activated another key or deactivated while this was in
        // flight: that wins, and this answer is about a license that's gone.
        guard let current = storage.load(), current.key == stored.key, current.activationID == stored.activationID else {
            if case .checking = state { state = .unlicensed("") }
            return
        }
        switch verdict {
        case .valid(let d):
            guard accepts(d.benefitID) else { return lose(.wrongProduct) }
            var s = stored
            s.lastValidatedAt = now(); s.benefitID = d.benefitID; s.expiresAt = d.expiresAt
            s.email = d.email ?? s.email
            storage.save(s)
            state = .licensed(s)
        case .invalid(.expired) where stored.expiresAt.map { now() < $0.addingTimeInterval(PolarVerdicts.expiryGrace) } ?? false:
            // Polar says expired from the first second; the 72 h grace counts
            // from the expiry date it gave at the last good check.
            // Polar answered, so this Mac is online: only the expiry grace applies.
            state = .licensed(stored)
        case .invalid(let reason):
            lose(reason)
        case .unknown:
            // Never grants, never removes. Inside the offline grace it stands.
            if withinGrace(stored) {
                state = .licensed(stored)
            } else if !isUnlocked {
                state = .unlicensed("This Mac hasn't checked its license in \(Int(offlineGrace / 86_400)) days. Connect to the internet once to keep using it.")
            }
        }
    }

    /// A definite "no" from Polar. Removes the stored license, but a running
    /// session is never cut off: it takes effect at the next launch.
    private func lose(_ reason: InvalidReason) {
        storage.clear()
        storage.saveLostMessage(reason.message)
        if isUnlocked {
            notice = "\(reason.message) The app will lock the next time it opens."
        } else {
            state = .unlicensed(reason.message)
        }
    }

    private func accepts(_ benefitID: String) -> Bool {
        config.acceptedBenefitIDs.isEmpty || config.acceptedBenefitIDs.contains(benefitID.lowercased())
    }

    /// The user pasted a key. Returns an error message, or nil on success.
    @discardableResult
    func activate(rawKey: String) async -> String? {
        var key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "Enter your license key." }
        // One activation at a time: two in flight could use two seats.
        guard !activating else { return "Already activating. One moment." }
        activating = true
        defer { activating = false }

        // Same key as the one stored? Reuse this Mac's seat.
        if let stored = storage.load(), stored.key == key || stored.key == key.uppercased() {
            switch await client.validate(key: stored.key, activationID: stored.activationID) {
            case .valid(let d) where accepts(d.benefitID):
                var s = stored; s.lastValidatedAt = now(); s.expiresAt = d.expiresAt
                storage.save(s); storage.saveLostMessage(nil); state = .licensed(s); notice = nil
                return nil
            case .unknown:   // carrying on could use a second seat for this Mac
                return "Couldn't reach the license server. Is this Mac online?"
            default: break
            }
        }

        // Validate WITHOUT an activation first: a bad key never uses a seat.
        var check = await client.validate(key: key, activationID: nil)
        if case .invalid(.notFound) = check, key != key.uppercased() {
            let upper = key.uppercased()
            let retry = await client.validate(key: upper, activationID: nil)
            if case .valid = retry { key = upper; check = retry }
        }
        switch check {
        case .valid(let d):
            guard accepts(d.benefitID) else { return InvalidReason.wrongProduct.message }
        case .invalid(let reason): return reason.message
        case .unknown: return "Couldn't reach the license server. Is this Mac online?"
        }

        switch await client.activate(key: key, label: Self.deviceLabel) {
        case .failed(let message):
            return message
        case .activated(let id, let d):
            if !d.benefitID.isEmpty, !accepts(d.benefitID) {
                _ = await client.deactivate(key: key, activationID: id)
                return InvalidReason.wrongProduct.message
            }
            let s = StoredLicense(key: key, activationID: id, benefitID: d.benefitID, email: d.email,
                                  label: Self.deviceLabel, sandbox: config.sandbox,
                                  activatedAt: now(), lastValidatedAt: now(), expiresAt: d.expiresAt)
            // A different key replaces the stored one: free the old key's seat
            // on this Mac (best effort), or it stays used forever.
            if let old = storage.load(), old.key != key, old.sandbox == config.sandbox {
                _ = await client.deactivate(key: old.key, activationID: old.activationID)
            }
            storage.save(s); storage.saveLostMessage(nil)
            state = .licensed(s); notice = nil
            return nil
        }
    }

    /// Frees this Mac's seat. Returns an error message, or nil on success.
    @discardableResult
    func deactivate() async -> String? {
        guard let stored = storage.load() else { state = .unlicensed(""); return nil }
        switch await client.deactivate(key: stored.key, activationID: stored.activationID) {
        case true?:
            storage.clear(); storage.saveLostMessage(nil); notice = nil; state = .unlicensed(""); return nil
        case false?:
            return "The license server refused. Try again, or free the seat in the customer portal."
        case nil:
            return "Couldn't reach the license server. Deactivating needs the internet."
        }
    }

    func openCheckout() { open(config.checkoutURL) }
    func openPortal() { open(config.portalURL) }

    private func open(_ url: URL?) {
        #if canImport(AppKit)
        if let url { NSWorkspace.shared.open(url) }
        #endif
    }

    /// Shown in the customer's portal next to the seat. Cosmetic.
    static var deviceLabel: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }
}
