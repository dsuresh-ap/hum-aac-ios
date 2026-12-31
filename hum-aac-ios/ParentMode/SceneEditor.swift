// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import SwiftData
import HumConfig

/// A photo scene in edit mode. Drag on the photo to draw around something: the tile editor opens for its
/// words. Tap a part to select it; then drag it, or a corner to change its size.
struct SceneEditor: View {
    let board: Board
    @Binding var editor: TileEditorRequest?
    @Binding var errorMessage: String?
    let openFolder: (UUID) -> Void
    let changePhoto: () -> Void
    @Environment(AppModel.self) private var model
    @State private var selectedID: UUID?
    /// The shape of the next part.
    @State private var shape = HumArea.Shape.box
    @State private var confirmDelete: Tile?
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    /// An iPhone in landscape: the controls go beside the photo, so the photo keeps its height.
    private var short: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Tiles that still exist (an import or a synced change can delete one while it's drawn).
    private var tiles: [Tile] { (board.tiles ?? []).filter { $0.modelContext != nil && !$0.isDeleted } }
    private var selected: Tile? { tiles.first { $0.id == selectedID && $0.area != nil } }
    /// A part needs a place on the grid too: that's its reading order, and where older versions show it.
    private func isPart(_ tile: Tile) -> Bool { tile.area != nil && tile.row != nil && tile.column != nil }

    var body: some View {
        let outside = tiles.filter { !isPart($0) }.sorted { $0.createdAt < $1.createdAt }
        VStack(spacing: 0) {
            if let photo = model.scenePhoto(for: board) {
                let layout = short ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    SceneCanvas(photo: photo, parts: parts, selectedID: selectedID, shape: shape,
                                onDraw: add, onChange: change, onTap: tap)
                        .padding(Theme.gridPadding)
                    controls(photo: CGSize(width: photo.width, height: photo.height))
                        .frame(width: short ? 220 : nil)
                }
            } else {
                ContentUnavailableView {
                    Label("Hum can't read this photo", systemImage: "photo")
                } actions: {
                    Button("Change photo…", action: changePhoto)
                }
            }
            if !outside.isEmpty { tray(outside) }
        }
        // A tile found with Find.
        .task(id: model.editorHighlightID) {
            guard let id = model.editorHighlightID, tiles.contains(where: { $0.id == id }) else { return }
            selectedID = id
            model.editorHighlightID = nil
        }
        .confirmationDialog("Delete this tile?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible, presenting: confirmDelete) { tile in
            Button("Delete tile", role: .destructive) { model.store.delete(tile) }
        } message: { _ in
            Text("The photo stays the same. You can undo this.")
        }
    }

    private var parts: [SceneCanvas.Part] {
        tiles.filter(isPart).compactMap { tile in
            tile.area.map {
                SceneCanvas.Part(id: tile.id, label: tile.label, spokenText: tile.spokenText, area: $0, function: tile.function,
                                 colorHex: tile.colorHex, isFolder: tile.linkedBoardID != nil, isHidden: tile.isHidden)
            }
        }
    }

    // MARK: Changes

    private func add(_ area: HumArea) {
        guard let spot = model.store.nextSpot(on: board) else {
            errorMessage = String(localized: "This photo already has as many parts as Hum can keep.")
            return
        }
        selectedID = nil
        editor = TileEditorRequest(kind: .new(boardID: board.id, row: spot.row, column: spot.column), area: area)
    }

    private func change(_ id: UUID, _ area: HumArea) {
        guard let tile = tiles.first(where: { $0.id == id }), tile.area != area else { return }
        model.store.setArea(area, of: tile)
    }

    /// The first tap selects a part. A second one opens it.
    private func tap(_ id: UUID?) {
        if let id, id == selectedID {
            editor = TileEditorRequest(kind: .edit(tileID: id))
        } else {
            selectedID = id
        }
    }

    private func putInPhoto(_ tile: Tile) {
        guard model.store.setArea(tile.area ?? SceneEditing.middle(shape), of: tile) else {
            errorMessage = String(localized: "This photo already has as many parts as Hum can keep.")
            return
        }
        selectedID = tile.id
    }

    // MARK: Below the photo

    /// The shape of the selected part, or of the next one.
    private var shapeChoice: Binding<HumArea.Shape> {
        Binding(get: { selected?.area?.shape ?? shape }, set: { new in
            shape = new
            guard let selected, var area = selected.area else { return }
            area.shape = new
            change(selected.id, area)
        })
    }

    private func controls(photo: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let row = short ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            row {
                Picker("Shape", selection: shapeChoice) {
                    Label("Box", systemImage: "rectangle").tag(HumArea.Shape.box)
                    Label("Oval", systemImage: "oval").tag(HumArea.Shape.oval)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .frame(width: 110)
                .accessibilityIdentifier("sceneShape")
                if let selected {
                    Text(selected.label).font(.headline).lineLimit(1)
                    if !short { Spacer(minLength: 0) }
                    HStack(spacing: 12) {
                        Button("Edit", systemImage: "pencil") { editor = TileEditorRequest(kind: .edit(tileID: selected.id)) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("editScenePart")
                        more(selected)
                    }
                    .fixedSize()  // a long name is cut short, never the button
                } else {
                    Text("Drag on the photo to draw around something. Tap a part to change it.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !short { Spacer(minLength: 0) }
                }
            }
            .frame(minHeight: 56)  // three lines of help on an iPhone, so the photo doesn't move when one is selected
            if let area = selected?.area, SceneEditing.isHardToTap(area, photo: photo, in: model.boardArea) {
                Label("This part is small on your child's screen. Make it bigger, so it's easy to tap.", systemImage: "hand.tap")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("scenePartTooSmall")
            }
        }
        .padding(.horizontal, Theme.gridPadding + 4)
        .padding(.bottom, 10)
    }

    private func more(_ tile: Tile) -> some View {
        Menu {
            if let link = tile.linkedBoardID {
                Button("Open folder", systemImage: "folder") { openFolder(link) }
            }
            Button("Duplicate", systemImage: "plus.square.on.square") { selectedID = model.store.duplicate(tile)?.id }
            Button(tile.isHidden ? "Show tile" : "Hide tile", systemImage: tile.isHidden ? "eye" : "eye.slash") {
                model.store.setHidden(tile, !tile.isHidden)
            }
            Divider()
            Button("Delete tile", systemImage: "trash", role: .destructive) { confirmDelete = tile }
        } label: {
            Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly).font(.title3)
        }
        .fixedSize()
        .accessibilityIdentifier("scenePartMore")
    }

    /// Tiles of this board that aren't in the photo.
    private func tray(_ outside: [Tile]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(parts.contains { !$0.isHidden }
                 ? "Not in the photo, so your child doesn't see them. Tap one to put it in the photo."
                 : "Nothing in the photo to tap yet, so your child sees these as a grid. Tap one to put it in the photo.")
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(outside) { tile in
                        Button { putInPhoto(tile) } label: {
                            Text(verbatim: [tile.symbol, tile.label].compactMap { $0 }.joined(separator: " "))
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .foregroundStyle(Theme.tileInk(function: tile.function, hex: tile.colorHex))
                                .padding(.horizontal, 14).frame(minHeight: 44)
                                .background(Theme.tileColor(function: tile.function, hex: tile.colorHex), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Edit tile", systemImage: "pencil") { editor = TileEditorRequest(kind: .edit(tileID: tile.id)) }
                            Button("Delete tile", systemImage: "trash", role: .destructive) { confirmDelete = tile }
                        }
                        .accessibilityLabel(tile.label)
                        .accessibilityHint("Puts it in the middle of the photo")
                        .accessibilityIdentifier("outsidePhoto.\(tile.label)")
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(Theme.gridPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome)
    }
}

/// The photo with its parts, and the drags on it. It gets plain values, so a drag redraws only this.
struct SceneCanvas: View {
    struct Part: Identifiable {
        var id: UUID
        var label: String
        var spokenText: String
        var area: HumArea
        var function: TileFunction?
        var colorHex: String?
        var isFolder: Bool
        var isHidden: Bool
    }

    let photo: CGImage
    let parts: [Part]
    let selectedID: UUID?
    let shape: HumArea.Shape
    let onDraw: (HumArea) -> Void
    let onChange: (UUID, HumArea) -> Void
    let onTap: (UUID?) -> Void
    @Environment(AppModel.self) private var model

    private struct Drag { var start, now: CGPoint }
    /// Goes back to nil by itself, also when the system takes the touch away.
    @GestureState private var drag: Drag?

    var body: some View {
        GeometryReader { geo in
            let place = SceneMetrics.photoRect(CGSize(width: photo.width, height: photo.height), in: geo.size)
            let selected = parts.first { $0.id == selectedID }
            let change = drag.flatMap { result(of: $0, selected: selected, in: place) }
            ZStack(alignment: .topLeading) {
                Image(decorative: photo, scale: 1)
                    .resizable()
                    .clipShape(.rect(cornerRadius: SceneMetrics.photoCorner, style: .continuous))
                    .placed(at: place)
                ForEach(backToFront) { part in
                    partView(part, at: change?.id == part.id ? change!.rect : SceneMetrics.rect(of: part.area, in: place), in: place)
                }
                if let change, change.id == nil {
                    AreaShape(isOval: shape == .oval, cornerRadius: SceneMetrics.corner(of: change.rect.size))
                        .stroke(style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                        .foregroundStyle(Color.accentColor)
                        .placed(at: change.rect)
                }
                if let selected {
                    handles(around: change?.id == selected.id ? change!.rect : SceneMetrics.rect(of: selected.area, in: place))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(.rect)
            .gesture(gesture(selected: selected, in: place))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sceneCanvas")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.editorBoardArea = $0 }
    }

    /// Like on the child's screen: small parts on top.
    private var backToFront: [Part] {
        parts.sorted { $0.area.width * $0.area.height > $1.area.width * $1.area.height }
    }

    private func partView(_ part: Part, at rect: CGRect, in place: CGRect) -> some View {
        let isSelected = part.id == selectedID
        return SceneOutline(shape: AreaShape(isOval: part.area.shape == .oval, cornerRadius: SceneMetrics.corner(of: rect.size)),
                            function: part.function, hex: part.colorHex)
            .accessibilityElement()
            .accessibilityLabel(part.isHidden ? Text("\(part.label). Says: \(part.spokenText). Hidden")
                                : Text("\(part.label). Says: \(part.spokenText)"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onTap(part.id) }
            .accessibilityActions {
                ForEach(SceneEditing.Step.allCases, id: \.self) { step in
                    Button(Self.name(of: step)) { onChange(part.id, SceneEditing.stepped(part.area, step)) }
                }
            }
            .accessibilityIdentifier("scenePart.\(part.label)")
            // After the accessibility modifiers: a label can be wider than a small part.
            .overlay(alignment: model.settings.labelPosition == .top ? .top : .bottom) {
                SceneLabel(label: part.label, isFolder: part.isFolder, isHidden: part.isHidden, function: part.function,
                           hex: part.colorHex, showsText: true, fontSize: SceneMetrics.labelSize(for: rect, in: place))
                    .fixedSize()
                    .padding(.vertical, 6)
                    .accessibilityHidden(true)
            }
            .opacity(part.isHidden ? 0.55 : 1)
            .placed(at: rect)
    }

    private static func name(of step: SceneEditing.Step) -> LocalizedStringKey {
        switch step {
        case .bigger: "Make bigger"
        case .smaller: "Make smaller"
        case .left: "Move left"
        case .right: "Move right"
        case .up: "Move up"
        case .down: "Move down"
        }
    }

    private func handles(around rect: CGRect) -> some View {
        ForEach(SceneEditing.Corner.allCases, id: \.self) { corner in
            let point = SceneEditing.handle(corner, of: rect)
            Circle().fill(Color.accentColor)
                .overlay { Circle().strokeBorder(.white, lineWidth: 2.5) }
                .shadow(radius: 2)
                .placed(at: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        }
        .accessibilityHidden(true)
    }

    /// What a drag has done so far. No `id`: it draws a new part.
    private func result(of drag: Drag, selected: Part?, in place: CGRect) -> (id: UUID?, rect: CGRect)? {
        guard !SceneEditing.isTap(from: drag.start, to: drag.now) else { return nil }
        let offset = CGSize(width: drag.now.x - drag.start.x, height: drag.now.y - drag.start.y)
        let rect = selected.map { SceneMetrics.rect(of: $0.area, in: place) }
        switch (SceneEditing.action(at: drag.start, selected: rect), selected, rect) {
        case (.move, let part?, let rect?): return (part.id, SceneEditing.moved(rect, by: offset, in: place))
        case (.resize(let corner), let part?, let rect?):
            return (part.id, SceneEditing.resized(rect, corner, by: offset, in: place))
        default: return SceneEditing.drawn(from: drag.start, to: drag.now, in: place).map { (nil, $0) }
        }
    }

    private func gesture(selected: Part?, in place: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($drag) { value, drag, _ in drag = Drag(start: value.startLocation, now: value.location) }
            .onEnded { value in
                if SceneEditing.isTap(from: value.startLocation, to: value.location) {
                    onTap(SceneEditing.part(at: value.startLocation, in: place, of: parts.map { ($0.id, $0.area) }))
                    return
                }
                guard let change = result(of: Drag(start: value.startLocation, now: value.location), selected: selected, in: place)
                else { return }
                if let id = change.id, let selected {
                    onChange(id, SceneEditing.area(change.rect, in: place, shape: selected.area.shape, extra: selected.area.extra))
                } else {
                    onDraw(SceneEditing.area(change.rect, in: place, shape: shape))
                }
            }
    }
}
