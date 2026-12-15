// UpdaterController.swift: Sparkle 2 auto-updates.
// Gainware Frameworks (public domain, Unlicense).
//
// Drop into the app target (the one that links Sparkle). Then:
//   SwiftUI:  @StateObject private var updater = UpdaterController()
//             .commands { CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: updater) } }
//   AppKit:   let updater = UpdaterController()   // keep a strong reference
//             menuItem.target = updater; menuItem.action = #selector(UpdaterController.checkForUpdates(_:))
//
// What it adds over a bare SPUStandardUpdaterController:
//   * A check at EVERY launch, not only once per SUScheduledCheckInterval:
//     probe without UI, then present the standard dialog only if an update
//     exists. When up to date it stays silent.
//   * The dialog comes to the front, even for menu-bar (LSUIElement) apps,
//     where Sparkle shows a background find BEHIND other apps.
//   * A "busy" veto (isBusy): no check, no dialog, no relaunch while your app
//     is doing something that must not be interrupted.
//   * Does nothing in a bare `swift run` binary or when SUFeedURL is empty.
//   * Logs every step: "I never got the update dialog" can't be debugged
//     without them.

import AppKit
import Combine
import os
import Sparkle
import SwiftUI

@MainActor
final class UpdaterController: NSObject, ObservableObject {
    /// Enables "Check for Updates…" only while a check can start.
    @Published private(set) var canCheckForUpdates = false

    /// Return true while an update must NOT interrupt (recording, a live show,
    /// an export). Checks are deferred, never dropped: the scheduler backs up.
    var isBusy: () -> Bool = { false }

    /// Seconds after launch before the launch probe (let startup settle).
    var launchProbeDelay: TimeInterval = 8

    private var controller: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "update")

    // Launch probe state: probe, arm on a find, present after the probe's
    // session has closed.
    private var launchProbe = false
    private var pendingPresent = false
    private var probeAttempts = 0

    /// - Parameter checkAtLaunch: probe the feed a few seconds after every launch.
    init(checkAtLaunch: Bool = true) {
        super.init()
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app", !feed.isEmpty else {
            log.notice("[update] off: not running from an .app bundle with an SUFeedURL")
            return
        }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        controller = c
        cancellable = c.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
        if checkAtLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + launchProbeDelay) { [weak self] in
                self?.probeForUpdatesAtLaunch()
            }
        }
    }

    /// The menu item. The user-initiated path always presents front and
    /// center, and it ignores "Skip This Version" (as it should for a manual check).
    @objc func checkForUpdates(_ sender: Any?) {
        guard let controller else { return }
        if isBusy() {
            let alert = NSAlert()
            alert.messageText = "Finish what you're doing first"
            alert.informativeText = "Updating quits and relaunches the app. Try again when you're done."
            alert.runModal()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(sender)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    // MARK: Launch probe

    private func probeForUpdatesAtLaunch() {
        guard let updater = controller?.updater else { return }
        guard updater.automaticallyChecksForUpdates else { log.notice("[update] launch probe skipped: the user turned automatic checks off"); return }
        guard !isBusy() else { log.notice("[update] launch probe skipped: busy"); return }
        probeAttempts += 1
        launchProbe = true
        log.notice("[update] launch probe #\(self.probeAttempts) canCheck=\(updater.canCheckForUpdates)")
        // UI-less. Sparkle sometimes drops it silently right after launch (no
        // callback, no error), so a watchdog retries.
        updater.checkForUpdateInformation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.launchProbe else { return }
            self.launchProbe = false
            if self.probeAttempts < 3 {
                self.log.notice("[update] probe got no answer, retrying")
                self.probeForUpdatesAtLaunch()
            } else {
                self.log.notice("[update] probe gave up; the scheduled check is the backstop")
            }
        }
    }

    fileprivate func probeFound(_ item: SUAppcastItem) {
        guard launchProbe else { return }
        launchProbe = false
        // An automatic nag must honor "Skip This Version".
        if let skipped = UserDefaults.standard.string(forKey: "SUSkippedVersion"), skipped == item.versionString {
            log.notice("[update] \(item.displayVersionString) was skipped by the user")
            return
        }
        // Do NOT call checkForUpdates() here: the probe's session is still open
        // and Sparkle would silently ignore it. Arm, and present when it closes.
        pendingPresent = true
        log.notice("[update] found \(item.displayVersionString); presenting when the probe closes")
    }

    fileprivate func probeFoundNothing() { launchProbe = false }

    fileprivate func cycleFinished(_ check: SPUUpdateCheck, error: Error?) {
        guard check == .updateInformation else { return }
        launchProbe = false
        guard pendingPresent, error == nil else { pendingPresent = false; return }
        pendingPresent = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let controller = self.controller, !self.isBusy() else { return }
            self.log.notice("[update] presenting the update dialog")
            NSApp.activate(ignoringOtherApps: true)
            controller.checkForUpdates(nil)
        }
    }
}

// MARK: - Sparkle delegates (Sparkle calls these on the main thread)

extension UpdaterController: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        MainActor.assumeIsolated { probeFound(item) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { probeFoundNothing() }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        MainActor.assumeIsolated { cycleFinished(updateCheck, error: error) }
    }

    /// The busy veto for scheduled and background checks (silent by design).
    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        let busy = MainActor.assumeIsolated { isBusy() }
        if busy && updateCheck != .updates {
            throw NSError(domain: "UpdaterController", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Busy; the check will run later."])
        }
    }
}

extension UpdaterController: SPUStandardUserDriverDelegate {
    // Don't opt in to supportsGentleScheduledUpdateReminders unless you also
    // build the reminder UI. Claiming it without one can hide scheduled
    // update alerts in menu-bar apps. (Sparkle logs a harmless warning about it
    // for LSUIElement apps.)

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        // Menu-bar apps: bring the dialog to the front.
        MainActor.assumeIsolated { NSApp.activate(ignoringOtherApps: true) }
    }
}

// MARK: - SwiftUI menu item

/// `CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: updater) }`
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: UpdaterController
    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates(nil) }
            .disabled(!updater.canCheckForUpdates)
    }
}
