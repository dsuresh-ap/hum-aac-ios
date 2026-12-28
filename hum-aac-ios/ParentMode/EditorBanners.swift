// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Always-visible reminder that this is the grown-up editing view, with Back (inside a folder) and
/// the grid-size control.
struct EditBand: View {
    let board: Board
    let parentName: String?
    let onBack: () -> Void
    let onGridSize: () -> Void
    let onChangePhoto: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    /// iPhone (narrow) or an iPhone in landscape (short): one short line of help at most.
    private var tight: Bool {
        #if os(iOS)
        if verticalSizeClass == .compact { return true }
        #endif
        return sizeClass == .compact
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let parentName {
                Button(action: onBack) {
                    Label(parentName, systemImage: "chevron.backward")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Back to \(parentName)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Editing \(board.name)")
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                // iPhone: one short line, so the grid keeps the room (BUGS.md, HUM-010).
                // A scene's help is under the photo.
                if board.isScene {
                    if !tight {
                        Text("Your child taps these parts of the photo. Your child sees changes when you tap Done.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if tight {
                    if parentName == nil {
                        Text("Tap a tile to change it. Drag to move.")
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                } else {
                    Text("Tap a tile to change it. Tap an empty spot to add one. To move a tile, drag it. To put a tile inside a folder, drop it on the folder's Open button. Your child sees changes when you tap Done.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if board.isScene {
                photoMenu
            } else {
                Button(action: onGridSize) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2")
                        Text("\(board.columns) across").monospacedDigit()
                    }
                    .font(.callout.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Tile size: \(board.columns) across")
                .accessibilityHint("Makes the tiles on this board bigger or smaller")
                .accessibilityIdentifier("gridSize")
            }
        }
        .padding(.horizontal, Theme.gridPadding + 4)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.editBand)
    }

    /// What a scene has in place of the tile size.
    private var photoMenu: some View {
        Menu {
            Button("Change photo…", systemImage: "photo", action: onChangePhoto)
            Toggle("Show outlines and labels", isOn: Binding(get: { !board.hideOutlines }, set: { model.store.setHideOutlines(!$0, of: board) }))
        } label: {
            Label("Photo", systemImage: "photo").font(.callout.weight(.semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .accessibilityIdentifier("scenePhotoMenu")
    }
}

/// What a finished import did, at the top of the editor until the parent closes it: where the new
/// boards went, with a button to open them (BUGS.md, HUM-027 and HUM-047).
struct ImportBanner: View {
    let report: ImportReport
    let onOpen: (UUID) -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(report.message).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let id = report.folderID {
                Button("Open") { onOpen(id) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("openImported")
            }
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close this message")
                .help("Close this message")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12).padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("importBanner")
    }
}

/// A short message after a move, e.g. "Moved “juice” into Food." with a button to open the folder.
struct EditNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let folderID: UUID?
}

struct NoticeBanner: View {
    let notice: EditNotice
    let onOpen: (UUID) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
            Text(notice.text).font(.callout.weight(.semibold))
            if let id = notice.folderID {
                Button("Open folder") { onOpen(id) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: .capsule)
        .padding(.bottom, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }
}
