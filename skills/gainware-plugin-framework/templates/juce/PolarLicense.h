// PolarLicense.h: Polar.sh license keys for an audio plugin (JUCE 7/8,
// juce_core only). Header-only. Gainware Plugin Framework (public domain, Unlicense).
//
// The same rules as the Gainware Mac App Framework's Swift template, adapted
// to a plugin:
//   * The license lives in ONE file shared by every format and instance:
//     ~/Library/Application Support/<Vendor>/<Product>/license.json (0600).
//     Never juce::PropertiesFile in the host's domain, never the Keychain.
//   * The audio thread only ever reads an atomic flag: isUnlocked().
//   * Network calls block, so run them off the message and audio threads
//     (launchCheckAsync(), or your own juce::Thread / ThreadPool).
//   * Validate once per PROCESS (PolarLicense::shared()), not per instance.
//     shared() is deliberately never destroyed, so a background check can't
//     outlive it when a host or scanner tears the plugin down.
//   * Only Polar's definite "no" (revoked / expired / not found / seat
//     released) removes a license. Offline, timeouts, 5xx, 429, 403 and
//     non-Polar 404s never do. 30 days of offline grace; 72 h past a key's
//     expiry (Polar says "expired" at once, so the grace is applied here).
//     Setting the clock back never extends the offline grace.
//   * A license lost mid-session takes effect at the next load, never mid-session.
//   * Validate before activate (a typo never burns a seat), upper-case retry,
//     reuse the stored seat for the same key.
//
// Use:
//   PolarLicense& lic = gainware::PolarLicense::shared (makeConfig());   // processor constructor: keep the reference
//   lic.restore();              // processor constructor: reads the license file only, no network (scanners are fine)
//   lic.launchCheckAsync();     // prepareToPlay or the editor: the background re-check (once per process)
//   ...processBlock: if (! lic.isUnlocked()) { /* demo behaviour */ }
//   ...editor "Activate" button (on a background thread):
//       auto error = lic.activate (keyText);   // empty string = success
#pragma once

#include <juce_core/juce_core.h>
#include <atomic>
#include <mutex>
#include <optional>
#include <sys/stat.h>

namespace gainware
{

struct PolarConfig
{
    juce::String organizationId;          // public, from the Polar dashboard
    juce::String vendorFolder;            // "My Company"  -> Application Support/<vendor>/<product>
    juce::String productFolder;           // "My Plugin"
    juce::String productName;             // shown in User-Agent / meta.app
    juce::String productVersion;          // e.g. JucePlugin_VersionString
    juce::StringArray acceptedBenefitIds; // lower-case uuids; empty = any key of the org
    bool sandbox = false;

    bool isConfigured() const { return organizationId.isNotEmpty(); }
    juce::String apiBase() const
    {
        return juce::String (sandbox ? "https://sandbox-api.polar.sh" : "https://api.polar.sh")
             + "/v1/customer-portal/license-keys/";
    }
};

enum class VerdictKind { valid, invalid, unknown };
enum class InvalidReason { none, notFound, revoked, expired, seatReleased, wrongProduct, other };

struct Verdict
{
    VerdictKind kind = VerdictKind::unknown;
    InvalidReason reason = InvalidReason::none;
    juce::String detail, benefitId, email;
    std::optional<juce::Time> expiresAt;
    bool needsRecheck = false;   // "not found" while an activation id was sent

    static Verdict unknown (juce::String why) { Verdict v; v.detail = std::move (why); return v; }
    static Verdict invalid (InvalidReason r, juce::String d = {}) { Verdict v; v.kind = VerdictKind::invalid; v.reason = r; v.detail = std::move (d); return v; }

    juce::String message() const
    {
        switch (reason)
        {
            case InvalidReason::notFound:     return "That license key wasn't found. Check it for typos.";
            case InvalidReason::revoked:      return "This license is no longer active.";
            case InvalidReason::expired:      return "This license has expired.";
            case InvalidReason::seatReleased: return "This computer's activation was released. Enter your key to activate again.";
            case InvalidReason::wrongProduct: return "That license key is for a different product.";
            case InvalidReason::other:        return detail;
            case InvalidReason::none:         break;
        }
        return detail;
    }
};

struct StoredLicense
{
    juce::String key, activationId, benefitId, email, label;
    bool sandbox = false;
    juce::Time lastValidatedAt;
    std::optional<juce::Time> expiresAt;

    juce::var toVar() const
    {
        auto* o = new juce::DynamicObject();
        o->setProperty ("key", key);                 o->setProperty ("activationId", activationId);
        o->setProperty ("benefitId", benefitId);     o->setProperty ("email", email);
        o->setProperty ("label", label);             o->setProperty ("sandbox", sandbox);
        o->setProperty ("lastValidatedAt", lastValidatedAt.toISO8601 (true));
        o->setProperty ("expiresAt", expiresAt ? juce::var (expiresAt->toISO8601 (true)) : juce::var());
        return juce::var (o);
    }

    static std::optional<StoredLicense> fromVar (const juce::var& v)
    {
        if (! v.isObject() || v["key"].toString().isEmpty() || v["activationId"].toString().isEmpty())
            return std::nullopt;
        StoredLicense s;
        s.key = v["key"].toString();               s.activationId = v["activationId"].toString();
        s.benefitId = v["benefitId"].toString();   s.email = v["email"].toString();
        s.label = v["label"].toString();           s.sandbox = (bool) v["sandbox"];
        s.lastValidatedAt = parseTime (v["lastValidatedAt"].toString());
        if (v["expiresAt"].isString()) s.expiresAt = parseTime (v["expiresAt"].toString());
        return s;
    }

    /// ISO 8601 with any number of fraction digits. Polar sends microseconds
    /// ("...T12:00:00.123456Z"); juce::Time::fromISO8601 reads at most 3 and
    /// fails on more. Returns Time() (0 ms) when unreadable.
    static juce::Time parseTime (const juce::String& text)
    {
        auto s = text.trim();
        auto dot = s.indexOfChar (s.indexOfChar ('T') + 1, '.');
        if (s.indexOfChar ('T') > 0 && dot > 0)
        {
            int end = dot + 1;
            while (end < s.length() && juce::CharacterFunctions::isDigit (s[end])) ++end;
            auto digits = s.substring (dot + 1, juce::jmin (end, dot + 4)).paddedRight ('0', 3);
            s = s.substring (0, dot + 1) + digits + s.substring (end);
        }
        return juce::Time::fromISO8601 (s);
    }
};

class PolarLicense
{
public:
    static constexpr juce::int64 offlineGraceMs = (juce::int64) 30 * 24 * 3600 * 1000;
    static constexpr juce::int64 expiryGraceMs  = (juce::int64) 72 * 3600 * 1000;

    explicit PolarLicense (PolarConfig c) : config (std::move (c)) {}

    /// One instance per process, shared by every plugin instance. Created on
    /// first use and never destroyed (on purpose): a background check may
    /// still be running when the host quits or a scanner drops the plugin.
    static PolarLicense& shared (const PolarConfig& c)
    {
        static PolarLicense* instance = new PolarLicense (c);
        return *instance;
    }

    /// Audio-thread safe.
    bool isUnlocked() const noexcept { return ! config.isConfigured() || unlocked.load (std::memory_order_relaxed); }

    /// Why a license was lost, in this session or the one before: show it in the editor.
    juce::String pendingNotice() const { std::lock_guard<std::mutex> l (mutex); return notice; }

    std::optional<StoredLicense> stored() const { return load(); }

    /// Cheap (one small file read, no network), safe in the processor
    /// constructor and during host scans. Unlocks from a recently checked
    /// license. While locked it looks again on every call, so a license
    /// activated in another format or app shows up when the editor opens.
    void restore()
    {
        if (! config.isConfigured() || unlocked) return;
        if (auto s = load(); s && s->sandbox == config.sandbox && withinGrace (*s))
            unlocked = true;
        else if (! s)
        {
            std::lock_guard<std::mutex> l (mutex);
            if (notice.isEmpty()) notice = lostFile().loadFileAsString();
        }
    }

    /// restore(), then the background re-check once per process. Call it from prepareToPlay
    /// or when the editor opens, not from the constructor: hosts and
    /// validators create and drop processors by the dozen while scanning.
    void launchCheckAsync()
    {
        restore();
        if (! config.isConfigured() || launched.exchange (true)) return;
        juce::Thread::launch ([this] { revalidate(); });
    }

    /// BLOCKING. Returns an error message, or an empty string on success.
    juce::String activate (const juce::String& rawKey)
    {
        auto key = rawKey.trim();
        if (key.isEmpty()) return "Enter your license key.";
        if (activating.exchange (true)) return "Already activating. One moment.";   // two at once could use two seats
        struct Done { std::atomic<bool>& f; ~Done() { f = false; } } done { activating };
        ++generation;   // a background re-check that started earlier must not overwrite this

        if (auto s = load(); s && (s->key == key || s->key == key.toUpperCase()))
        {
            auto v = validate (s->key, s->activationId);
            if (v.kind == VerdictKind::valid && accepts (v.benefitId))
            {
                s->lastValidatedAt = juce::Time::getCurrentTime(); s->expiresAt = v.expiresAt;
                save (*s); unlocked = true; clearNotice();
                return {};
            }
            if (v.kind == VerdictKind::unknown)   // carrying on could use a second seat for this computer
                return "Couldn't reach the license server. Is this computer online?";
        }

        auto check = validate (key, {});
        if (check.kind == VerdictKind::invalid && check.reason == InvalidReason::notFound && key != key.toUpperCase())
        {
            auto upper = key.toUpperCase();
            auto retry = validate (upper, {});
            if (retry.kind == VerdictKind::valid) { key = upper; check = retry; }
        }
        if (check.kind == VerdictKind::unknown) return "Couldn't reach the license server. Is this computer online?";
        if (check.kind == VerdictKind::invalid) return check.message();
        if (! accepts (check.benefitId)) return Verdict::invalid (InvalidReason::wrongProduct).message();

        // Before using a seat: a sandboxed host or a folder with the wrong
        // owner would lose the license and burn another seat on every try.
        if (! canSave()) return cannotSaveMessage();

        auto* meta = new juce::DynamicObject();
        meta->setProperty ("app", config.productName);
        meta->setProperty ("app_version", config.productVersion);
        auto* body = new juce::DynamicObject();
        body->setProperty ("key", key);
        body->setProperty ("organization_id", config.organizationId);
        body->setProperty ("label", computerName());
        body->setProperty ("meta", juce::var (meta));

        auto r = post ("activate", juce::var (body));
        if (! r.ok) return "Couldn't reach the license server. Is this computer online?";
        auto json = juce::JSON::parse (r.body);
        if (r.status >= 200 && r.status < 300 && json["id"].isString())
        {
            auto lk = classify (json["license_key"]);
            StoredLicense s;
            s.key = key; s.activationId = json["id"].toString();
            s.benefitId = lk.benefitId; s.email = lk.email; s.label = computerName();
            s.sandbox = config.sandbox; s.lastValidatedAt = juce::Time::getCurrentTime(); s.expiresAt = lk.expiresAt;
            if (s.benefitId.isNotEmpty() && ! accepts (s.benefitId))
            {
                deactivateRemote (s);
                return Verdict::invalid (InvalidReason::wrongProduct).message();
            }
            // A different key replaces the stored one: free the old key's seat
            // on this computer (best effort), or it stays used forever.
            auto old = load();
            if (! save (s)) { deactivateRemote (s); return cannotSaveMessage(); }
            if (old && old->key != s.key && old->sandbox == config.sandbox)
                deactivateRemote (*old);
            unlocked = true; clearNotice();
            return {};
        }
        auto detail = json["detail"].toString();
        if (r.status == 403 && detail.containsIgnoreCase ("limit"))
            return "Every seat on this license is in use. Free one in the customer portal, or deactivate the computer you're replacing.";
        if (r.status == 404) return Verdict::invalid (InvalidReason::notFound).message();
        return detail.isNotEmpty() ? detail : "The license server refused the activation (HTTP " + juce::String (r.status) + ").";
    }

    /// BLOCKING. Frees this computer's seat. Empty string = success.
    juce::String deactivate()
    {
        ++generation;   // a background re-check in flight must not save the seat back
        auto s = load();
        if (! s) { unlocked = false; return {}; }
        auto result = deactivateRemote (*s);
        if (! result.has_value()) return "Couldn't reach the license server. Deactivating needs the internet.";
        if (! *result) return "The license server refused. Try again, or free the seat in the customer portal.";
        ++generation;
        removeFile(); clearNotice(); unlocked = false;
        return {};
    }

    // ---- pure rules (unit-testable) -------------------------------------------

    static bool isNotFound (juce::String d)
    {
        d = d.trim().trimCharactersAtStart (".").trimCharactersAtEnd (".").trim();
        return d.isEmpty() || d.equalsIgnoreCase ("not found");
    }

    static Verdict classify (const juce::var& json, juce::Time now = juce::Time::getCurrentTime())
    {
        if (! json["status"].isString() || ! json["benefit_id"].isString())
            return Verdict::unknown ("Incomplete answer from the license server.");
        if (json["status"].toString() != "granted") return Verdict::invalid (InvalidReason::revoked);
        Verdict v; v.kind = VerdictKind::valid;
        v.benefitId = json["benefit_id"].toString().toLowerCase();
        v.email = json["customer"]["email"].toString();
        auto exp = json["expires_at"];
        if (! exp.isVoid() && ! exp.isUndefined())
        {
            if (! exp.isString()) return Verdict::unknown ("Unreadable expiry date.");
            auto t = StoredLicense::parseTime (exp.toString());
            if (t.toMilliseconds() == 0) return Verdict::unknown ("Unreadable expiry date.");
            if (now.toMilliseconds() >= t.toMilliseconds() + expiryGraceMs) return Verdict::invalid (InvalidReason::expired);
            v.expiresAt = t;
        }
        return v;
    }

    static Verdict verdict (int status, const juce::String& body, bool sentActivationId)
    {
        auto json = juce::JSON::parse (body);
        if (status >= 200 && status < 300)
            return json.isObject() ? classify (json) : Verdict::unknown ("Unreadable answer from the license server.");
        if (status == 404 && json["error"].toString() == "ResourceNotFound")
        {
            auto d = json["detail"].toString().trim();
            if (d == "License key is no longer active.") return Verdict::invalid (InvalidReason::revoked);
            if (d == "License key has expired.")         return Verdict::invalid (InvalidReason::expired);
            if (isNotFound (d))
            {
                if (! sentActivationId) return Verdict::invalid (InvalidReason::notFound);
                auto v = Verdict::unknown ("recheck"); v.needsRecheck = true; return v;
            }
            return Verdict::invalid (InvalidReason::other, d);
        }
        return Verdict::unknown ("The license server couldn't be reached (HTTP " + juce::String (status) + ").");
    }

    /// BLOCKING. Exposed for tests and tools.
    Verdict validate (const juce::String& key, const juce::String& activationId)
    {
        auto* body = new juce::DynamicObject();
        body->setProperty ("key", key);
        body->setProperty ("organization_id", config.organizationId);
        if (activationId.isNotEmpty()) body->setProperty ("activation_id", activationId);
        auto r = post ("validate", juce::var (body));
        if (! r.ok) return Verdict::unknown ("offline");
        auto v = verdict (r.status, r.body, activationId.isNotEmpty());
        if (! v.needsRecheck) return v;
        auto again = validate (key, {});      // the key exists but this activation doesn't
        if (again.kind == VerdictKind::valid) return Verdict::invalid (InvalidReason::seatReleased);
        return again;
    }

private:
    struct Response { bool ok = false; int status = 0; juce::String body; };

    PolarConfig config;
    std::atomic<bool> unlocked { false }, launched { false }, activating { false };
    std::atomic<int> generation { 0 };   // bumped by activate/deactivate; a re-check from an older one is dropped
    mutable std::mutex mutex;
    juce::String notice;

    Response post (const juce::String& endpoint, const juce::var& body) const
    {
        juce::URL url (config.apiBase() + endpoint);
        juce::WebInputStream stream (url.withPOSTData (juce::JSON::toString (body, true)), true);
        // Polar sits behind Cloudflare, which rejects some default user agents.
        stream.withExtraHeaders ("Content-Type: application/json\r\nAccept: application/json\r\nUser-Agent: "
                                 + config.productName.removeCharacters (" ") + "/" + config.productVersion + " (macOS)")
              .withConnectionTimeout (12000);
        Response r;
        if (! stream.connect (nullptr)) return r;
        r.status = stream.getStatusCode();
        r.ok = r.status > 0;
        r.body = stream.readEntireStreamAsString();
        return r;
    }

    std::optional<bool> deactivateRemote (const StoredLicense& s)
    {
        auto* body = new juce::DynamicObject();
        body->setProperty ("key", s.key);
        body->setProperty ("organization_id", config.organizationId);
        body->setProperty ("activation_id", s.activationId);
        auto r = post ("deactivate", juce::var (body));
        if (! r.ok) return std::nullopt;
        if (r.status >= 200 && r.status < 300) return true;
        auto json = juce::JSON::parse (r.body);
        return r.status == 404 && json["error"].toString() == "ResourceNotFound" && isNotFound (json["detail"].toString());
    }

    /// Checked recently enough to work offline and not past its own expiry
    /// grace. A last check in the future means the clock was set back: stale.
    static bool withinGrace (const StoredLicense& s, juce::Time now = juce::Time::getCurrentTime())
    {
        auto elapsed = (now - s.lastValidatedAt).inMilliseconds();
        if (elapsed < -(juce::int64) 3600 * 1000 || elapsed >= offlineGraceMs) return false;   // an hour of skew is fine
        return ! s.expiresAt || now.toMilliseconds() < s.expiresAt->toMilliseconds() + expiryGraceMs;
    }

    void revalidate()
    {
        const int gen = generation.load();
        auto s = load();
        if (! s || s->sandbox != config.sandbox) { return; }
        auto v = validate (s->key, s->activationId);
        if (gen != generation.load()) return;   // activated or deactivated meanwhile: that wins
        if (v.kind == VerdictKind::valid)
        {
            if (! accepts (v.benefitId)) return lose (Verdict::invalid (InvalidReason::wrongProduct));
            s->lastValidatedAt = juce::Time::getCurrentTime(); s->benefitId = v.benefitId; s->expiresAt = v.expiresAt;
            if (v.email.isNotEmpty()) s->email = v.email;
            save (*s); unlocked = true;
        }
        else if (v.kind == VerdictKind::invalid && v.reason == InvalidReason::expired && s->expiresAt
                 && juce::Time::getCurrentTime().toMilliseconds() < s->expiresAt->toMilliseconds() + expiryGraceMs)
        {
            unlocked = true;   // within 72 h of the expiry Polar gave at the last good check
        }
        else if (v.kind == VerdictKind::invalid)
        {
            lose (v);
        }
        // unknown: never grants, never removes. The grace decided at launch stands.
    }

    void removeFile() { std::lock_guard<std::mutex> l (mutex); licenseFile().deleteFile(); }

    void lose (const Verdict& v)
    {
        removeFile();
        std::lock_guard<std::mutex> l (mutex);
        lostFile().replaceWithText (v.message());   // so the next load can say why it is locked
        notice = v.message();
        if (unlocked) notice += " The plugin will lock the next time it loads.";   // never mid-session
    }

    void clearNotice() { std::lock_guard<std::mutex> l (mutex); notice.clear(); lostFile().deleteFile(); }
    juce::File lostFile() const { return licenseFile().getSiblingFile ("license-lost.txt"); }

    bool accepts (const juce::String& benefitId) const
    {
        return config.acceptedBenefitIds.isEmpty() || config.acceptedBenefitIds.contains (benefitId.toLowerCase());
    }

    juce::File licenseFile() const
    {
        return juce::File::getSpecialLocation (juce::File::userApplicationDataDirectory)   // ~/Library on macOS
                   .getChildFile ("Application Support").getChildFile (config.vendorFolder)
                   .getChildFile (config.productFolder).getChildFile ("license.json");
    }

    std::optional<StoredLicense> load() const
    {
        std::lock_guard<std::mutex> l (mutex);
        auto f = licenseFile();
        return f.existsAsFile() ? StoredLicense::fromVar (juce::JSON::parse (f)) : std::nullopt;
    }

    juce::String cannotSaveMessage() const
    {
        return "This license can't be saved in " + licenseFile().getParentDirectory().getFullPathName()
             + ", so it wasn't activated. Check that folder's permissions, or activate in another host or the standalone app.";
    }

    /// Whether the license file can be written, tried for real (a sandbox
    /// refuses writes that the permission bits allow).
    bool canSave() const
    {
        std::lock_guard<std::mutex> l (mutex);
        auto f = licenseFile();
        if (f.getParentDirectory().createDirectory().failed()) return false;
        juce::TemporaryFile tmp (f);
        return tmp.getFile().replaceWithText ("{}");
    }

    /// False when the file could not be written.
    bool save (const StoredLicense& s)
    {
        std::lock_guard<std::mutex> l (mutex);
        auto f = licenseFile();
        f.getParentDirectory().createDirectory();
        juce::TemporaryFile tmp (f);                         // atomic replace
        if (! tmp.getFile().replaceWithText (juce::JSON::toString (s.toVar())) || ! tmp.overwriteTargetFileWithTemporary())
            return false;
        ::chmod (f.getFullPathName().toRawUTF8(), 0600);
        return true;
    }

    static juce::String computerName()
    {
        auto n = juce::SystemStats::getComputerName();
        return n.isNotEmpty() ? n : juce::String ("Mac");
    }
};

} // namespace gainware
