// UpdateCheck.h: "Version X is available" for an audio plugin (JUCE 7/8,
// juce_core + juce_events). Header-only. Gainware Plugin Framework (public
// domain, Unlicense).
//
// Plugins don't update themselves: a host has them loaded, and they live in
// root-owned folders. So the plugin only TELLS the user, and the user runs the
// new installer. publish-plugin.sh (UPDATES_JSON=1) writes the file this reads:
//   { "version": "1.2.0", "url": "https://...product page...",
//     "download": "https://.../MyPlugin-1.2.0.pkg", "notes": "...", "date": "..." }
//
// Rules:
//   * At most one fetch per process, and at most once a day (a timestamp file
//     next to the license), never on the audio thread, never blocking the UI.
//     Every editor that asks gets the answer (one opened later is told at once).
//   * Any failure is silent. A plugin that nags about the network is worse
//     than one that never says there's an update.
//   * Show it in the editor as a small link, never a modal dialog over the
//     user's session.
//
// Use (editor constructor):
//   gainware::UpdateCheck::run ({ "https://<owner>.github.io/<repo>/updates.json",
//                                 JucePlugin_VersionString, "My Company", "My Plugin" },
//       [safe = juce::Component::SafePointer (this)] (const gainware::UpdateInfo& u)
//       { if (safe) safe->showUpdateLink (u.version, u.url); });
#pragma once

#include <juce_core/juce_core.h>
#include <juce_events/juce_events.h>
#include <functional>
#include <mutex>
#include <vector>

namespace gainware
{

struct UpdateConfig
{
    juce::String updatesUrl;      // PERMANENT once shipped
    juce::String currentVersion;  // e.g. JucePlugin_VersionString
    juce::String vendorFolder;    // ~/Library/Application Support/<vendor>/<product>/
    juce::String productFolder;
};

struct UpdateInfo
{
    juce::String version, url, download, notes;
};

class UpdateCheck
{
public:
    /// Fetches on a background thread (once per process, at most once a day);
    /// calls onNewer on the MESSAGE thread, only when the published version is
    /// newer than the running one. Every call gets the answer: an editor
    /// opened later (or a second plugin instance) is told at once from the
    /// result already found, without another fetch.
    static void run (UpdateConfig cfg, std::function<void (const UpdateInfo&)> onNewer)
    {
        if (cfg.updatesUrl.isEmpty() || onNewer == nullptr)
            return;
        auto& st = state();
        bool startFetch = false;
        {
            std::lock_guard<std::mutex> l (st.mutex);
            if (st.done)
            {
                if (st.found.version.isNotEmpty())
                    juce::MessageManager::callAsync ([onNewer, info = st.found] { onNewer (info); });
                return;
            }
            st.waiting.push_back (std::move (onNewer));
            startFetch = ! st.fetching;
            st.fetching = true;
        }
        if (startFetch)
            juce::Thread::launch ([cfg] { finish (fetch (cfg)); });
    }

    /// "1.10.0" > "1.9.2"; "2.0" == "2.0.0"; a non-numeric tail ("1.2.0-beta") is ignored.
    static bool isNewer (const juce::String& published, const juce::String& running)
    {
        auto a = parts (published), b = parts (running);
        for (int i = 0; i < juce::jmax (a.size(), b.size()); ++i)
        {
            const int x = i < a.size() ? a[i] : 0, y = i < b.size() ? b[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    static UpdateInfo parse (const juce::String& json)
    {
        UpdateInfo u;
        auto v = juce::JSON::parse (json);
        if (auto* o = v.getDynamicObject())
        {
            u.version  = o->getProperty ("version").toString().trim();
            u.url      = o->getProperty ("url").toString();
            u.download = o->getProperty ("download").toString();
            u.notes    = o->getProperty ("notes").toString();
        }
        // Only ever open https links from the feed.
        if (! u.url.startsWithIgnoreCase ("https://"))      u.url.clear();
        if (! u.download.startsWithIgnoreCase ("https://")) u.download.clear();
        if (u.url.isEmpty()) u.url = u.download;
        return u;
    }

private:
    struct State
    {
        std::mutex mutex;
        bool fetching = false, done = false;
        UpdateInfo found;   // version empty = nothing newer
        std::vector<std::function<void (const UpdateInfo&)>> waiting;
    };

    /// Never destroyed (on purpose): the fetch thread may outlive the plugin's
    /// last instance when a host quits.
    static State& state() { static auto* s = new State(); return *s; }

    /// BLOCKING (background thread). The newer version found, or an empty one.
    static UpdateInfo fetch (const UpdateConfig& cfg)
    {
        auto stamp = stampFile (cfg);
        const auto now = juce::Time::getCurrentTime();
        juce::String body;
        if (stamp.existsAsFile()
            && now - stamp.getLastModificationTime() < juce::RelativeTime::hours (24)
            && stamp.getLastModificationTime() <= now + juce::RelativeTime::hours (1))
        {
            body = stamp.loadFileAsString();          // checked recently: re-announce what was found then
        }
        else
        {
            auto opts = juce::URL::InputStreamOptions (juce::URL::ParameterHandling::inAddress)
                            .withConnectionTimeoutMs (8000)
                            .withExtraHeaders ("User-Agent: " + cfg.productFolder.removeCharacters (" ") + "/" + cfg.currentVersion + " (macOS)");
            auto stream = juce::URL (cfg.updatesUrl).createInputStream (opts);
            if (stream == nullptr)
                return {};                            // offline: silent, try next session
            body = stream->readEntireStreamAsString();
            if (parse (body).version.isEmpty())
                return {};
            stamp.getParentDirectory().createDirectory();
            stamp.replaceWithText (body);             // also the daily throttle
        }
        auto info = parse (body);
        return (info.version.isNotEmpty() && isNewer (info.version, cfg.currentVersion)) ? info : UpdateInfo {};
    }

    static void finish (UpdateInfo info)
    {
        auto& st = state();
        std::vector<std::function<void (const UpdateInfo&)>> callbacks;
        {
            std::lock_guard<std::mutex> l (st.mutex);
            st.done = true; st.found = info;
            callbacks.swap (st.waiting);
        }
        if (info.version.isEmpty())
            return;
        for (auto& cb : callbacks)
            juce::MessageManager::callAsync ([cb, info] { cb (info); });
    }

    static juce::Array<int> parts (const juce::String& v)
    {
        juce::Array<int> r;
        for (auto& p : juce::StringArray::fromTokens (v.upToFirstOccurrenceOf ("-", false, false), ".", ""))
            r.add (p.getIntValue());
        return r;
    }

    static juce::File stampFile (const UpdateConfig& c)
    {
        return juce::File::getSpecialLocation (juce::File::userApplicationDataDirectory)
                   .getChildFile ("Application Support").getChildFile (c.vendorFolder)
                   .getChildFile (c.productFolder).getChildFile ("update-check.json");
    }
};

} // namespace gainware
