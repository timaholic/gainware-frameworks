// LicenseView.swift: the activation screen and a "Manage License" sheet.
// Gainware Frameworks (public domain, Unlicense). Restyle freely.

import SwiftUI

/// Shown in place of the app while it is locked. Buy comes first, then the
/// key field, then "find my key" (the customer portal).
struct LicenseView: View {
    @ObservedObject var license: LicenseManager
    @State private var key = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("Activate \(license.config.appName)").font(.title2.bold())
            if case .unlicensed(let message) = license.state, !message.isEmpty {
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if case .checking = license.state { ProgressView("Checking your license…") }

            if license.config.checkoutURL != nil {
                Button("Buy a License") { license.openCheckout() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            HStack {
                TextField("License key", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(activate)
                Button("Activate", action: activate).disabled(busy || key.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center) }
            if license.config.portalURL != nil {
                Button("Find my key / manage my Macs") { license.openPortal() }.buttonStyle(.link)
            }
        }
        .padding(28)
        .frame(width: 440)
    }

    private func activate() {
        // Return can still fire while a request is running (only the button
        // is disabled): two activations could use two seats.
        guard !busy, !key.isEmpty else { return }
        busy = true; error = nil
        Task {
            error = await license.activate(rawKey: key)
            busy = false
        }
    }
}

/// Settings > License, or a "Manage License…" menu item.
struct ManageLicenseView: View {
    @ObservedObject var license: LicenseManager
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let notice = license.notice {
                Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let l = license.storedLicense {
                LabeledContent("Licensed to", value: l.email ?? "—")
                LabeledContent("This Mac", value: l.label)
                LabeledContent("Key") { Text(l.key).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                if let e = l.expiresAt { LabeledContent("Expires", value: e.formatted(date: .abbreviated, time: .omitted)) }
                HStack {
                    Button("Deactivate This Mac…") { confirming = true }
                    if license.config.portalURL != nil { Button("Customer Portal") { license.openPortal() } }
                }
            } else if case .off = license.state {
                Text("Licensing is off in this build.").foregroundStyle(.secondary)
            } else {
                LicenseView(license: license)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
        }
        .padding()
        .confirmationDialog("Deactivate this Mac?", isPresented: $confirming) {
            Button("Deactivate", role: .destructive) {
                Task { error = await license.deactivate() }
            }
        } message: {
            Text("This frees the seat so you can use the license on another Mac. This Mac locks until you activate it again.")
        }
    }
}
