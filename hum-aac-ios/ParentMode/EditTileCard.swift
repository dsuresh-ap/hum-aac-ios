// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import SwiftData

/// A tile as shown in edit mode: the child's tile, plus a pencil, hidden state, and a small camera mark
/// when it still uses a placeholder emoji instead of a real photo.
struct EditTileCard: View {
    let tile: Tile
    /// For folder tiles: opens the folder's board in the editor.
    var onOpenFolder: (() -> Void)? = nil
    /// For folder tiles: a tile dropped on the "Open" chip moves inside the folder.
    var onDropIntoFolder: ((UUID) -> Bool)? = nil
    @State private var dropTargeted = false

    /// Deleted, so nothing on it may be read any more.
    private var isGone: Bool { tile.modelContext == nil || tile.isDeleted }

    private var ink: Color { Theme.tileInk(function: tile.function, hex: tile.colorHex) }

    /// What VoiceOver reads for the tile in edit mode.
    private var accessibilityText: String {
        if isGone { return "" }
        return tile.isHidden ? String(localized: "\(tile.label). Says: \(tile.spokenText). Hidden")
            : String(localized: "\(tile.label). Says: \(tile.spokenText)")
    }

    var body: some View {
        // A tile deleted by an import or a synced change can be drawn once more before its board
        // updates; reading its picture then would crash SwiftData.
        if isGone {
            Color.clear
        } else {
            card
        }
    }

    private var card: some View {
        GeometryReader { geo in
            // Checked again here: this runs later than `body`, and Undo of a big import can delete the
            // tile in between (BUGS.md, HUM-038).
            if isGone {
                Color.clear
            } else {
                cardFace(geo)
            }
        }
        .contentShape(.rect(cornerRadius: Theme.tileCorner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(isGone ? "" : "editTile.\(tile.label)")
        .accessibilityActions {
            if let onOpenFolder { Button("Open folder", action: onOpenFolder) }
        }
    }

    private func cardFace(_ geo: GeometryProxy) -> some View {
        Group {
            let size = min(geo.size.width, geo.size.height)
            // Narrow tiles (iPhone, big boards) keep their badges in a strip above the picture, so nothing
            // covers it, and the folder's Open button sits in a corner, so tapping the picture edits the
            // tile (BUGS.md, HUM-006 and HUM-007).
            let compact = geo.size.width < 150 || geo.size.height < 120
            // Wide, short tiles (iPhone in landscape): picture beside the label, like the child sees it,
            // with the badges down the right-hand side.
            let wide = TileShape.isWide(geo.size)
            Group {
                if wide {
                    let side = max(geo.size.height - 12, 0)
                    HStack(spacing: 8) {
                        picture(fontSize: side * 0.7).frame(width: side, height: side)
                        TileLabel(text: tile.label, fontSize: max(13, geo.size.height * 0.24),
                                  width: geo.size.width - side - 60)
                            .foregroundStyle(ink)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.leading, 6).padding(.vertical, 6).padding(.trailing, 36)
                } else {
                    VStack(spacing: 4) {
                        picture(fontSize: size * (compact ? 0.3 : 0.36))
                        TileLabel(text: tile.label, fontSize: max(13, size * 0.11), width: geo.size.width - (compact ? 12 : 20))
                            .foregroundStyle(ink)
                    }
                    .padding(.horizontal, compact ? 6 : 10)
                    .padding(.bottom, compact ? 6 : 10)
                    .padding(.top, compact ? 30 : 10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Theme.tileColor(function: tile.function, hex: tile.colorHex), in: .rect(cornerRadius: Theme.tileCorner, style: .continuous))
            .opacity(tile.isHidden ? 0.45 : 1)
            .overlay(alignment: wide ? .bottomTrailing : .topLeading) {
                HStack(spacing: 6) {
                    if compact || wide, let onOpenFolder { openButton(onOpenFolder, compact: true) }
                    if tile.isHidden { Image(systemName: "eye.slash") }
                    // The "no photo yet" reminder only where there's room for it.
                    if tile.imageData == nil && !compact { Image(systemName: "camera").accessibilityLabel("No photo yet") }
                    if tile.audioData != nil { Image(systemName: "waveform").accessibilityLabel("Has a recording") }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ink.opacity(0.45))
                .padding(compact ? 4 : 10)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "pencil")
                    .font((compact ? Font.caption2 : .footnote).weight(.bold))
                    .foregroundStyle(Theme.ink.opacity(0.55))
                    .frame(width: compact ? 22 : 28, height: compact ? 22 : 28)
                    .background(.background.opacity(0.6), in: .circle)
                    .padding(compact ? 4 : 8)
            }
            .overlay(alignment: .top) {
                // Top edge, between the badges and the pencil, so it never covers the label.
                if !compact && !wide, let onOpenFolder {
                    openButton(onOpenFolder, compact: geo.size.width < 150 && !dropTargeted)
                        .padding(.top, 8)
                }
            }
        }
    }

    /// The tile's photo, or its emoji at `fontSize`. Fit, like child mode: never wider or taller than the tile.
    @ViewBuilder
    private func picture(fontSize: CGFloat) -> some View {
        if let data = tile.imageData, let image = PlatformImage.cachedThumbnail(data) {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .clipShape(.rect(cornerRadius: Theme.tileCorner * 0.6, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(tile.symbol ?? "")
                .font(.system(size: fontSize))
                .minimumScaleFactor(0.3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// "Open" on a folder tile. A tile dropped on it moves inside the folder.
    private func openButton(_ action: @escaping () -> Void, compact: Bool) -> some View {
        Button(action: action) {
            Label(dropTargeted ? "Put inside" : "Open", systemImage: "folder.fill")
                .labelStyle(OpenFolderLabelStyle(compact: compact && !dropTargeted))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 4 : 6)
                .background(dropTargeted ? AnyShapeStyle(Color.accentColor.opacity(0.35)) : AnyShapeStyle(.background.opacity(0.75)), in: .capsule)
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(UUID.init(uuidString:)), let onDropIntoFolder else { return false }
            return onDropIntoFolder(id)
        } isTargeted: { dropTargeted = $0 && onDropIntoFolder != nil }
        .help("Open the folder. Drop a tile here to put it inside.")
        .accessibilityLabel("Open folder")
    }
}

/// Icon and title on roomy tiles, icon only on narrow ones (iPhone).
private struct OpenFolderLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}

#if DEBUG
/// Edit-mode cards with a square picture (like Image Playground's): it must stay inside the tile.
#Preview("Edit cards fit pictures") {
    let picture: Data? = {
        let context = CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.2, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        return context?.makeImage().flatMap { ImageProcessing.jpegData($0) }
    }()
    let folder = Tile(label: "Food", spokenText: "", row: 0, column: 0)
    folder.imageData = picture
    folder.linkedBoardID = UUID()
    let tile = Tile(label: "snack", spokenText: "Let's have a snack", row: 0, column: 1)
    tile.imageData = picture
    return HStack(spacing: 12) {
        EditTileCard(tile: folder, onOpenFolder: {}).frame(width: 260, height: 150)
        EditTileCard(tile: tile).frame(width: 130, height: 200)
    }
    .padding()
    .background(Theme.background)
}
#endif
