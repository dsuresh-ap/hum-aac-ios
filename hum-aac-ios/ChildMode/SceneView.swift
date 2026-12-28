// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// A photo scene: the whole photo, with parts the child taps. Each part is a tile, and speaks like one.
///
/// The photo is never cropped and never scrolls, so everything in it stays where the child learned it.
struct SceneView: View {
    let snapshot: BoardSnapshot
    let scene: BoardSnapshot.Scene
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            let photo = SceneMetrics.photoRect(CGSize(width: scene.photo.width, height: scene.photo.height),
                                               in: geo.size, fold: geo.fold)
            ZStack(alignment: .topLeading) {
                Image(decorative: scene.photo, scale: 1)
                    .resizable()
                    .clipShape(.rect(cornerRadius: SceneMetrics.photoCorner, style: .continuous))
                    .placed(at: photo)
                areas(in: photo)
            }
        }
        // VoiceOver goes through the areas in grid order, like on the other boards.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scene")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.childBoardArea = $0 }
    }

    private func areas(in photo: CGRect) -> some View {
        let settings = model.settings
        let hint = model.finderHint
        // Back to front: where two areas overlap, the smaller one is on top and gets the touch.
        let placed = SceneMetrics.backToFront(snapshot.cells.joined().compactMap { $0 })
        return ZStack(alignment: .topLeading) {
            ForEach(placed, id: \.cell.id) { item in
                let rect = SceneMetrics.rect(of: item.area, in: photo)
                SceneAreaView(cell: item.cell, isOval: item.area.shape == .oval, showsOutline: scene.showsOutlines,
                              speakOnTouchDown: settings.activation == .touchDown) { tapTime in
                    model.tap(item.cell, tapTime: tapTime)
                }
                .placed(at: rect)
                .accessibilitySortPriority(-Double(item.order))
            }
            // Labels and the finder's ring lie over all areas and never take a touch.
            ForEach(placed, id: \.cell.id) { item in
                let rect = SceneMetrics.rect(of: item.area, in: photo)
                if scene.showsOutlines, settings.showLabels || item.cell.linkedBoardID != nil {
                    let width = SceneMetrics.labelWidth(for: rect, in: photo)
                    SceneLabel(label: item.cell.label, isFolder: item.cell.linkedBoardID != nil, function: item.cell.function,
                               hex: item.cell.colorHex, showsText: settings.showLabels,
                               fontSize: SceneMetrics.labelSize(for: rect, in: photo))
                        .padding(.vertical, 6)
                        .frame(width: width, height: rect.height, alignment: settings.labelPosition == .top ? .top : .bottom)
                        .offset(x: rect.midX - width / 2, y: rect.minY)
                }
                if hint == .tile(item.cell.id) {
                    FinderGlow(cornerRadius: SceneMetrics.corner(of: rect.size), isOval: item.area.shape == .oval)
                        .placed(at: rect)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Where a scene's photo, areas and labels go.
nonisolated enum SceneMetrics {
    static let photoCorner: CGFloat = 16

    /// The biggest place for the whole photo, in the middle. On a partly folded iPhone, it's on one side of
    /// the fold: the side where the photo is bigger.
    static func photoRect(_ photo: CGSize, in size: CGSize, fold: CGRect? = nil) -> CGRect {
        let whole = CGRect(origin: .zero, size: size)
        guard let fold else { return fit(photo, in: whole) }
        let sides = if fold.height >= fold.width {
            [CGRect(x: 0, y: 0, width: max(fold.minX, 0), height: size.height),
             CGRect(x: fold.maxX, y: 0, width: max(size.width - fold.maxX, 0), height: size.height)]
        } else {
            [CGRect(x: 0, y: 0, width: size.width, height: max(fold.minY, 0)),
             CGRect(x: 0, y: fold.maxY, width: size.width, height: max(size.height - fold.maxY, 0))]
        }
        let best = fit(photo, in: sides[0]), other = fit(photo, in: sides[1])
        return other.width > best.width ? other : best
    }

    private static func fit(_ photo: CGSize, in space: CGRect) -> CGRect {
        guard photo.width > 0, photo.height > 0 else { return .zero }
        let scale = min(space.width / photo.width, space.height / photo.height)
        let (width, height) = (photo.width * scale, photo.height * scale)
        return CGRect(x: space.midX - width / 2, y: space.midY - height / 2, width: width, height: height)
    }

    static func rect(of area: HumArea, in photo: CGRect) -> CGRect {
        CGRect(x: photo.minX + area.x * photo.width, y: photo.minY + area.y * photo.height,
               width: area.width * photo.width, height: area.height * photo.height)
    }

    /// The areas, biggest first, each with its place in the grid's reading order.
    static func backToFront(_ cells: [BoardSnapshot.Cell]) -> [(cell: BoardSnapshot.Cell, area: HumArea, order: Int)] {
        cells.enumerated().compactMap { order, cell in cell.area.map { (cell, $0, order) } }
            .sorted { a, b in
                let (sizeA, sizeB) = (a.1.width * a.1.height, b.1.width * b.1.height)
                return sizeA != sizeB ? sizeA > sizeB : a.2 < b.2
            }
    }

    static func corner(of size: CGSize) -> CGFloat { min(22, min(size.width, size.height) / 4) }

    /// One size for the whole photo, but smaller on a low area, so the label doesn't cover what's in it.
    static func labelSize(for rect: CGRect, in photo: CGRect) -> CGFloat {
        let normal = min(max(min(photo.width, photo.height) * 0.035, 14), 26)
        return max(min(normal, rect.height * 0.18), 11)
    }

    /// The widest a label can be, centered on its area, without leaving the photo.
    static func labelWidth(for rect: CGRect, in photo: CGRect) -> CGFloat {
        max(0, 2 * min(rect.midX - photo.minX, photo.maxX - rect.midX))
    }
}

/// One area of a scene.
private struct SceneAreaView: View {
    let cell: BoardSnapshot.Cell
    let isOval: Bool
    let showsOutline: Bool
    let speakOnTouchDown: Bool
    let onTap: (UInt64) -> Void

    @State private var pressed = false

    var body: some View {
        GeometryReader { geo in
            let shape = AreaShape(isOval: isOval, cornerRadius: SceneMetrics.corner(of: geo.size))
            shape.fill(Color.white.opacity(pressed ? 0.35 : 0))
                .overlay {
                    // Without outlines it still shows while a finger is on it: the child sees what they touched.
                    if showsOutline || pressed {
                        SceneOutline(shape: shape, function: cell.function, hex: cell.colorHex)
                    }
                }
                .contentShape(shape)
                .modifier(TouchToSpeak(speakOnTouchDown: speakOnTouchDown, pressed: $pressed,
                                       contains: { shape.path(in: CGRect(origin: .zero, size: geo.size)).contains($0) },
                                       onTap: onTap))
        }
        .modifier(TileAccessibility(cell: cell, onTap: onTap))
    }
}

/// An area's outline: the tile's color between two dark lines, so it shows on light and dark photos.
struct SceneOutline: View {
    let shape: AreaShape
    let function: TileFunction?
    let hex: String?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let width: CGFloat = contrast == .increased ? 6 : 4
        shape.strokeBorder(Color.black.opacity(0.55), lineWidth: width + 2)
            .overlay { shape.inset(by: 1).strokeBorder(Theme.outlineColor(function: function, hex: hex), lineWidth: width) }
    }
}

extension View {
    /// Puts the view at `rect` in a stack that starts at the top left.
    func placed(at rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
    }
}

/// An area's label, on its tile's color. A small folder mark shows that it opens another board.
struct SceneLabel: View {
    let label: String
    let isFolder: Bool
    var isHidden = false
    let function: TileFunction?
    let hex: String?
    let showsText: Bool
    let fontSize: CGFloat

    var body: some View {
        HStack(spacing: 5) {
            if isFolder {
                Image(systemName: "folder.fill").font(.system(size: fontSize * 0.7, weight: .bold)).opacity(0.7)
            }
            if isHidden { Image(systemName: "eye.slash").font(.system(size: fontSize * 0.7, weight: .bold)) }
            if showsText {
                Text(label)
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .foregroundStyle(Theme.tileInk(function: function, hex: hex))
        .padding(.horizontal, fontSize * 0.6)
        .padding(.vertical, fontSize * 0.25)
        .background(Theme.tileColor(function: function, hex: hex), in: .capsule)
        .overlay { Capsule().strokeBorder(Color.black.opacity(0.25), lineWidth: 1) }
    }
}

/// A box with round corners, or an oval that fills the box.
nonisolated struct AreaShape: InsettableShape {
    var isOval: Bool
    var cornerRadius: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: min(inset, rect.width / 2), dy: min(inset, rect.height / 2))
        return isOval ? Path(ellipseIn: rect)
            : Path(roundedRect: rect, cornerRadius: max(cornerRadius - inset, 0), style: .continuous)
    }

    func inset(by amount: CGFloat) -> AreaShape {
        var copy = self
        copy.inset += amount
        return copy
    }
}
