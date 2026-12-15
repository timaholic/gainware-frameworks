# Licensing inside the app

Templates: `templates/swift/PolarLicensing.swift` (config, Polar client,
verdict rules, storage, `LicenseManager`) and `templates/swift/LicenseView.swift`
(activation screen + Manage License). Both are plain Swift with no
dependencies. They build cleanly in Swift 5 and Swift 6 language modes and
run on macOS 13+.

## Wire it in

```swift
@main
struct MyApp: App {
    @StateObject private var license = LicenseManager()
    var body: some Scene {
        WindowGroup {
            Group {
                if license.isUnlocked { ContentView() } else { LicenseView(license: license) }
            }
            .task { await license.launch() }
        }
        Settings { ManageLicenseView(license: license) }
    }
}
```

Xcode projects: add the `Polar…` keys from `templates/Info.plist.keys.xml`.
SwiftPM projects: `templates/Info.plist` already has them, filled from
`release.env` by `build-app.sh`.

## Choose what "unlicensed" means

Ask the developer. The template locks the whole app (`isUnlocked`). Other
models are a few lines on top of `license.isUnlocked`:

| Model | How | Good for |
|---|---|---|
| Locked until activated | `if license.isUnlocked { … } else { LicenseView }` | apps with a separate free trial key |
| **Demo per launch** | unlicensed = full app, but the core feature runs N minutes per launch; relaunch for more | live / pro tools: fine to evaluate, useless to work with |
| Feature-limited | gate only export / save / pro features | creative apps |
| Trial keys | issue time-limited Polar keys (a License Keys benefit with an expiry, on a $0 product) | no trial clock to code or to cheat |

A local "14-day trial" clock is possible, but it needs clock-rollback
handling and shared state if there are several apps. Start with one of the
above.

## The rules the template implements (keep them)

1. **Fails open until the store exists.** `gateEnforced` is false when the
   org id or checkout URL is missing, and in DEBUG builds unless
   `GMF_LICENSE_FORCE=1`. A lock with no way to buy out of it is a bug.
2. **Only Polar's definite "no" removes a license**: 404 `ResourceNotFound`
   with "License key is no longer active." (revoked), "License key has
   expired.", "Not found" (with an activation id, after re-checking without
   one: the seat was released). **Never** on: no network, timeouts, 5xx, 429,
   403 on validate, a 404 without Polar's `error` field (a captive portal or a
   retired API version), or an unreadable body.
3. **Never mid-session.** A license lost while the app runs shows a notice
   and takes effect at the next launch, where the activation screen says why.
4. **Offline grace**: 30 days since the last successful check. **Expiry
   grace**: 72 h past a key's own `expires_at`.
5. **Validate before activate**, so a typo or another product's key never
   uses a seat. Then check `benefit_id` against `PolarAcceptedBenefitIDs`
   when the org sells several products.
6. **Upper-case retry**: Polar issues upper-case keys and matches exactly.
7. **Reuse the seat**: re-entering the stored key re-validates its existing
   activation instead of activating again.
8. **Storage is UserDefaults, not the Keychain.** A Keychain item's access is
   bound to the signature that created it: a debug and a release build then
   prompt for the login password on every launch, with no clean fix. The key
   is the buyer's own purchase. Polar's seat limit is the real protection.
   For plugins (or an app + plugin sharing one license) use
   `FileLicenseStorage(folder: "<Vendor>/<Product>")`.

## Polar's license-key API (what the client sends)

Public endpoints, no token (`sandbox-api.polar.sh` for the sandbox):

```
POST https://api.polar.sh/v1/customer-portal/license-keys/validate
     {"key", "organization_id", ["activation_id"]}
POST …/activate    {"key", "organization_id", "label", "meta": {"app", "app_version"}}
POST …/deactivate  {"key", "organization_id", "activation_id"}
```

- Send a real `User-Agent` (`MyApp/1.2 (macOS)`): Polar sits behind
  Cloudflare. Don't send a `Polar-Version` header, `benefit_id` or
  `conditions`.
- validate 200: the key object at top level (`status` "granted",
  `benefit_id`, `expires_at`, `customer.email`). activate 200: the activation
  (`id` = activation id) with the key nested under `license_key`.
- Errors are `{"error": "<Class>", "detail": "<message>"}`. Seat limit on
  activate: 403 `NotPermitted`, detail containing "limit".
- Validating **without** `activation_id` never uses a seat.
- `meta.app_version` is recorded per activation, so version-limited licenses
  ("updates for 2 years") can be added later without changing anything.

## Threat model

Keep honest people honest. Anyone can patch a binary. Don't spend time on
obfuscation or anti-debugging. Spend it on making the paid path smooth: Buy
opens checkout, the receipt has the key, activation takes one paste, and
moving to a new Mac is self-service.
