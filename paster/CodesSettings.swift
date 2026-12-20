//
//  CodesSettings.swift
//  paster
//
//  The Settings pane where verification codes are added, renamed and removed.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Which Settings pane is showing. Held outside the window so the panel's
/// "Add Code" can open Settings on the Codes pane rather than wherever it was
/// left.
enum SettingsPane: Hashable {
    case general, style, shortcut, privacy, codes, mcp, terminal
}

@Observable
final class SettingsRouter {
    var pane: SettingsPane = .general
}

/// Adding an account lives here rather than in the panel: the panel is a
/// non-activating window that goes away as soon as it loses key, so an open
/// dialog or an alert — both of which adding an account needs — has nowhere
/// to stand on it. A Settings window is an ordinary one.
struct CodesSettings: View {
    var vault: OTPVault

    @State private var selection: OTPEntry.ID?
    @State private var notice: Notice?
    @State private var renameTarget: OTPEntry?
    @State private var newName = ""
    @State private var removalTarget: OTPEntry?
    @State private var enteringKey = false

    struct Notice: Equatable {
        var text: String
        var isError: Bool
    }

    private var selected: OTPEntry? {
        vault.entries.first { $0.id == selection }
    }

    var body: some View {
        Form {
            Section("Verification codes") {
                if let error = vault.loadError, case .keychain(let status) = error {
                    Label(String(localized: "The Keychain could not be read (error \(Int(status))). Unlock it and open this pane again."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if vault.entries.isEmpty {
                    Text("No codes yet. Add one below from the QR code a website shows when you turn on two-factor authentication.")
                        .foregroundStyle(.secondary)
                } else {
                    List(selection: $selection) {
                        ForEach(vault.entries) { entry in
                            row(entry)
                                .tag(entry.id)
                                .contextMenu {
                                    Button("Rename…") { beginRename(entry) }
                                    Button("Remove…", role: .destructive) { removalTarget = entry }
                                }
                        }
                        .onMove { source, destination in
                            perform { try vault.move(fromOffsets: source, toOffset: destination) }
                        }
                    }
                    .frame(height: 156)
                    .onDeleteCommand { removalTarget = selected }

                    HStack {
                        Button("Rename…") { if let selected { beginRename(selected) } }
                            .disabled(selected == nil)
                        Button("Remove…") { removalTarget = selected }
                            .disabled(selected == nil)
                        Spacer()
                        Text("Drag to reorder. The panel's ⌘1–⌘9 follow this order.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("Add a code") {
                HStack {
                    Button("Choose QR Code Image…", action: chooseImage)
                    Button("Paste from Clipboard", action: addFromClipboard)
                    Button("Enter Setup Key…") { enteringKey = true }
                    Spacer()
                }
                if let notice {
                    Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(notice.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.green))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Turn on two-factor authentication on the website, then save its QR code as an image, copy a screenshot of it (⌃⇧⌘4), or copy the setup key it offers instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Privacy") {
                Label("Kept only in your Keychain, on this Mac", systemImage: "key.fill")
                Label("QR code images are read once and not kept", systemImage: "qrcode")
                Label("Codes stay hidden until you click their eye or paste them, after Touch ID or your password", systemImage: "touchid")
                Label("Setup links are never saved to the clipboard history", systemImage: "hand.raised.fill")
            }
        }
        .formStyle(.grouped)
        .defaultScrollAnchor(.top)
        .frame(height: 560)
        .onAppear { vault.loadIfNeeded() }
        .alert("Rename", isPresented: Binding(get: { renameTarget != nil },
                                              set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let target = renameTarget {
                    perform { try vault.rename(target.id, to: newName) }
                }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .confirmationDialog(removalTitle,
                            isPresented: Binding(get: { removalTarget != nil },
                                                 set: { if !$0 { removalTarget = nil } }),
                            titleVisibility: .visible,
                            presenting: removalTarget) { entry in
            Button("Remove", role: .destructive) {
                perform { try vault.remove(entry.id) }
                if selection == entry.id { selection = nil }
                notice = nil
            }
        } message: { _ in
            Text("Its codes will no longer be available here. Make sure you can still sign in to it another way.")
        }
        .sheet(isPresented: $enteringKey) {
            SetupKeySheet { entry in
                record([add(entry)], clearsClipboard: false)
            }
        }
    }

    private func row(_ entry: OTPEntry) -> some View {
        HStack(spacing: 10) {
            CodeMonogram(entry: entry, side: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(entry.digits == 6 ? String(localized: "6 digits") : String(localized: "\(entry.digits) digits"))
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private var removalTitle: String {
        String(localized: "Remove “\(removalTarget?.name ?? "")”?")
    }

    private func beginRename(_ entry: OTPEntry) {
        newName = entry.name
        renameTarget = entry
    }

    // MARK: Adding

    /// What one setup link came to.
    private enum Outcome {
        case added(OTPEntry)
        case duplicate(String)
        case migration
        case notTOTP
        case failed(String)
    }

    private func add(_ entry: OTPEntry) -> Outcome {
        do {
            switch try vault.add(entry) {
            case .added: return .added(entry)
            case .duplicate(let name): return .duplicate(name)
            }
        } catch {
            return .failed(Self.describe(error))
        }
    }

    private func outcomes(for payloads: [String]) -> [Outcome] {
        payloads.filter(TOTP.isSetupLink).map { link in
            if TOTP.isMigrationLink(link) { return .migration }
            guard let entry = TOTP.parse(link) else { return .notTOTP }
            return add(entry)
        }
    }

    /// Picks image files the same way the Privacy pane picks apps: a modal
    /// open panel, which a Settings window can host.
    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose a picture of an authenticator QR code.")
        guard panel.runModal() == .OK else { return }

        var payloads: [String] = []
        for url in panel.urls {
            payloads += (try? TOTP.qrPayloads(inImageAt: url)) ?? []
        }
        guard payloads.contains(where: TOTP.isSetupLink) else {
            notice = Notice(text: String(localized: "No authenticator QR code was found in that picture."), isError: true)
            return
        }
        record(outcomes(for: payloads), clearsClipboard: false)
    }

    /// A copied setup link, or a copied picture of the QR code — a screenshot
    /// taken with ⌃⇧⌘4 goes straight to the clipboard.
    private func addFromClipboard() {
        let pasteboard = NSPasteboard.general
        var payloads: [String] = []
        if let text = pasteboard.string(forType: .string), TOTP.isSetupLink(text) {
            payloads = [text]
        } else if let image = NSImage(pasteboard: pasteboard),
                  let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            payloads = (try? TOTP.qrPayloads(in: picture)) ?? []
        }
        guard payloads.contains(where: TOTP.isSetupLink) else {
            notice = Notice(text: String(localized: "The clipboard holds no authenticator QR code or setup link."), isError: true)
            return
        }
        record(outcomes(for: payloads), clearsClipboard: true)
    }

    /// Says what happened, in one line, and selects what was added. A
    /// successful add from the clipboard also empties it: what is on it is
    /// the account's secret.
    private func record(_ outcomes: [Outcome], clearsClipboard: Bool) {
        var added: [OTPEntry] = []
        var duplicates: [String] = []
        var failure: String?
        var sawMigration = false
        for outcome in outcomes {
            switch outcome {
            case .added(let entry): added.append(entry)
            case .duplicate(let name): duplicates.append(name)
            case .failed(let reason): failure = failure ?? reason
            case .migration: sawMigration = true
            case .notTOTP: break
            }
        }

        if let last = added.last { selection = last.id }
        if clearsClipboard, !added.isEmpty || !duplicates.isEmpty {
            NSPasteboard.general.clearContents()
        }

        if let failure {
            notice = Notice(text: failure, isError: true)
        } else if added.count == 1 {
            notice = Notice(text: String(localized: "Added \(added[0].name)."), isError: false)
        } else if added.count > 1 {
            notice = Notice(text: String(localized: "Added \(added.count) accounts."), isError: false)
        } else if let name = duplicates.first {
            notice = Notice(text: String(localized: "\(name) is already here."), isError: false)
        } else if sawMigration {
            notice = Notice(text: String(localized: "That is a Google Authenticator export, which holds several accounts in a form this app cannot read. Add each account from its own QR code or setup key."), isError: true)
        } else {
            notice = Notice(text: String(localized: "That QR code is not for time-based codes (TOTP)."), isError: true)
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            notice = Notice(text: Self.describe(error), isError: true)
        }
    }

    private static func describe(_ error: Error) -> String {
        if case OTPError.keychain(let status) = error {
            return String(localized: "The Keychain refused the change (error \(Int(status))).")
        }
        return error.localizedDescription
    }
}

/// The key a website offers under "Can't scan the code?", typed or pasted in.
private struct SetupKeySheet: View {
    var onAdd: (OTPEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var key = ""

    private var entry: OTPEntry? { TOTP.entry(name: name, setupKey: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter Setup Key")
                .font(.headline)
            Form {
                TextField("Name", text: $name, prompt: Text(verbatim: "GitHub"))
                TextField("Setup key", text: $key, prompt: Text(verbatim: "JBSW Y3DP EHPK 3PXP"))
                    .font(.body.monospaced())
            }
            Group {
                if !key.isEmpty, TOTP.decodeBase32(key) == nil {
                    Text("That does not look like a setup key: it uses only the letters A–Z and the digits 2–7.")
                        .foregroundStyle(.orange)
                } else {
                    Text("Shown by the website when it offers to let you type the key instead of scanning. Codes are six digits and change every 30 seconds.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    if let entry {
                        onAdd(entry)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
