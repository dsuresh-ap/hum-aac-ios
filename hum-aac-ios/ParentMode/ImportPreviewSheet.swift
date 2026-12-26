// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// The required preview before any import changes anything.
/// "3 new tiles, 2 changed tiles, 0 removed. No tiles will move." → Merge (default) or Replace everything.
struct ImportPreviewSheet: View {
    let pending: PendingImport
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: MergePlanner.Mode = .merge
    @State private var confirmReplace = false
    @State private var errorMessage: String?
    /// Set while the import runs; the sheet shows a progress bar and can't be closed.
    @State private var progress: ImportService.Progress?

    private var plan: MergePlanner.Plan { mode == .merge ? pending.merge : pending.replace }

    var body: some View {
        NavigationStack {
            Form {
                if let progress { ImportProgressSection(progress: progress) }

                Section {
                    Text(plan.summary.localizedSentence)
                        .font(.title3.weight(.semibold))
                        .accessibilityIdentifier("importSummary")
                } header: {
                    Text(pending.fileName)
                }

                Section {
                    Picker("How to import", selection: $mode) {
                        Text("Add to my boards").tag(MergePlanner.Mode.merge)
                        Text("Replace everything").tag(MergePlanner.Mode.replace)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(mode == .merge
                         ? "Adds new tiles and updates your tiles that are also in this file. Nothing already on your boards moves or is deleted."
                         : "Your boards become exactly what's in this file. Hum saves a backup of your current boards first.")
                }

                ImportChangesSection(plan: plan)

                let warnings = pending.loaded.warnings
                if !warnings.isEmpty {
                    Section("Good to know") {
                        ForEach(Array(warnings.prefix(8).enumerated()), id: \.offset) { _, issue in
                            Label(issue.localizedMessage, systemImage: "info.circle").font(.callout)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Import boards")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(progress != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .merge ? "Add" : "Replace…") {
                        if mode == .merge { apply() } else { confirmReplace = true }
                    }
                    .disabled(progress != nil)
                    .accessibilityIdentifier("applyImport")
                }
            }
            .confirmationDialog("Replace all your boards?", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace everything", role: .destructive) { apply() }
            } message: {
                Text("\(pending.replace.summary.localizedSentence) Hum saves a backup of your current boards first. You can undo this.")
            }
            .alert("Import didn't work", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
            .disabled(progress != nil)
        }
        .interactiveDismissDisabled(progress != nil)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 460)
        #endif
    }

    /// One line per tile: “Let's go!”, or “snack: Let's have a snack.”, or “Chat (opens a folder)”.
    static func describe(_ tile: HumTile) -> String {
        let phrase = tile.spokenText.trimmingCharacters(in: .whitespaces)
        if phrase.isEmpty { return tile.linkedBoardID != nil ? String(localized: "\(tile.label) (opens a folder)") : tile.label }
        let bare = { (text: String) in text.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        if bare(phrase) == bare(tile.label) { return String(localized: "“\(phrase)”", comment: "Words in quotes.") }
        return String(localized: "\(tile.label): “\(phrase)”", comment: "A tile's label, then its phrase in quotes.")
    }

    private func apply() {
        guard progress == nil else { return }
        progress = .pictures(done: 0, total: 0)
        Task {
            defer { progress = nil }
            do {
                try await ImportService(model: model).apply(pending, mode: mode) { progress = $0 }
                dismiss()
            } catch {
                errorMessage = friendlyMessage(for: error)
            }
        }
    }
}

/// How far a running import is.
private struct ImportProgressSection: View {
    let progress: ImportService.Progress

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progress.message).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("importProgress")
        }
    }
}

/// The first new and changed tiles, by name. Works them out once for the whole list: a plan can hold
/// thousands of tiles.
private struct ImportChangesSection: View {
    let plan: MergePlanner.Plan
    /// The most new tiles, and the most changed tiles, named here.
    private static let maxListed = 30

    var body: some View {
        let incoming = plan.result.boards.flatMap(\.tiles) + plan.unplaced.map(\.tile)
        let newTiles = incoming.filter { plan.newTileIDs.contains($0.id) }.prefix(Self.maxListed)
        let changedTiles = incoming.filter { plan.changedTileIDs.contains($0.id) }.prefix(Self.maxListed)
        if !changedTiles.isEmpty || !newTiles.isEmpty {
            Section("What changes") {
                ForEach(newTiles, id: \.id) { tile in
                    Label { Text(ImportPreviewSheet.describe(tile)) } icon: { Image(systemName: "plus.circle.fill").foregroundStyle(.green) }
                }
                ForEach(changedTiles, id: \.id) { tile in
                    Label { Text(ImportPreviewSheet.describe(tile)) } icon: { Image(systemName: "pencil.circle.fill").foregroundStyle(.blue) }
                }
                let more = plan.newTileIDs.count + plan.changedTileIDs.count - newTiles.count - changedTiles.count
                if more > 0 {
                    Text("and \(more) more").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Shown while a file is read and checked in the background (a big setup takes a few seconds). The parent
/// can cancel; nothing changes until they choose in the preview. A file that can't be imported says why here.
struct ImportCheckingSheet: View {
    let check: ImportCheck
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Checking…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("importChecking")
                } header: {
                    Text(check.fileName)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Import boards")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelImportCheck() }.accessibilityIdentifier("cancelImportCheck")
                }
            }
            .alert("This file couldn't be imported", isPresented: Binding(
                get: { model.importError != nil },
                set: { if !$0 { model.importError = nil; model.cancelImportCheck() } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 460)
        #endif
    }
}

/// Shows the import preview (and import errors) for `model.importStage`: "Checking…", then the preview.
///
/// SwiftUI can't present a sheet from a view that is already presenting one, so a preview asked for
/// from inside a sheet (Setup & sharing) has to be shown by that sheet. The root view shows it the rest
/// of the time, and stands back while a sheet that hosts its own preview is open.
struct ImportPreviewHost: ViewModifier {
    /// False while the preview must wait (child mode, or a sheet above is hosting it instead).
    var isActive: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(
                get: { isActive ? model.importStage : nil },
                set: { if $0 == nil { close() } })) { stage in
                switch stage {
                case .checking(let check): ImportCheckingSheet(check: check)
                case .ready(let pending): ImportPreviewSheet(pending: pending)
                }
            }
            .alert("This file couldn't be imported", isPresented: Binding(
                get: { isActive && model.importError != nil && model.checkingImport == nil },
                set: { if !$0 { model.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
    }

    private func close() {
        if model.checkingImport != nil { model.cancelImportCheck() } else { model.pendingImport = nil }
    }
}
