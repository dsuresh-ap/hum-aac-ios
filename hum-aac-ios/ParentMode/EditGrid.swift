// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import SwiftData

/// The board grid in edit mode.
struct EditGrid: View {
    let board: Board
    @Binding var editor: TileEditorRequest?
    @Binding var errorMessage: String?
    @Binding var notice: EditNotice?
    let openFolder: (UUID) -> Void
    @Environment(AppModel.self) private var model
    @Query(sort: \Board.createdAt) private var boards: [Board]
    /// The smallest an edit tile gets (points). Below this the editor scrolls.
    static let minimumTile: CGFloat = 72

    /// The tile whose "Delete tile" was chosen from the long-press menu, waiting for the parent to confirm.
    @State private var confirmDelete: Tile?

    /// The board's rows plus a spare empty row to add tiles in (`BoardStore.editorRows`).
    private var rows: Int { BoardStore.editorRows(board) }
    private var columns: Int { board.columns }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let spacing = Theme.gridSpacing
                // Edit tiles never get smaller than this. When the board doesn't fit, the editor scrolls
                // instead of squeezing tiles on top of each other (iPhone in landscape, tall boards).
                // Tiles get the same shape as on the child's board, which scrolls too.
                let fitWidth = GridMetrics.tileWidth(across: geo.size.width, columns: columns, spacing: spacing)
                let fitHeight = GridMetrics.layout(in: geo.size, rows: board.rows, columns: columns, spacing: spacing).tileHeight
                let width = max(fitWidth, Self.minimumTile)
                let height = max(fitHeight, Self.minimumTile)
                let tallerThanScreen = height * CGFloat(rows) + spacing * CGFloat(rows - 1) > geo.size.height + 0.5
                let axes: Axis.Set = [fitWidth < Self.minimumTile ? .horizontal : [], tallerThanScreen ? .vertical : []]
                let byPosition = Dictionary(board.placedTiles.map { ("\($0.row!),\($0.column!)", $0) }, uniquingKeysWith: { a, _ in a })
                let grid = VStack(spacing: spacing) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<columns, id: \.self) { column in
                                slot(tile: byPosition["\(row),\(column)"], row: row, column: column,
                                     roomy: height >= 120 && width >= 120)
                                    .frame(width: width, height: height)
                                .id(byPosition["\(row),\(column)"]?.id)
                            }
                        }
                    }
                }
                .overlay(alignment: .top) {
                    // Where the child's screen ends, so the parent can keep important tiles above it.
                    if let fold = childFold, fold < rows {
                        FoldLine().offset(y: CGFloat(fold) * (height + spacing) - spacing / 2 - 1)
                    }
                }
                if axes.isEmpty {
                    grid
                } else {
                    // Dragging a tile near an edge scrolls, so far spots can still be reached.
                    ScrollViewReader { proxy in
                        ScrollView(axes) { grid }
                            .scrollIndicators(.never)
                            .accessibilityIdentifier("editGridScroll")
                            // A tile found with Find may be off screen.
                            .task(id: model.editorHighlightID) {
                                if let id = model.editorHighlightID { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                            }
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.editorBoardArea = $0 }
        // Every delete asks first, like the tile editor's.
        .confirmationDialog("Delete this tile?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible, presenting: confirmDelete) { tile in
            Button("Delete tile", role: .destructive) { model.store.delete(tile) }
        } message: { _ in
            Text("Its spot will be empty. Other tiles stay where they are. You can undo this.")
        }
    }

    /// How many rows the child sees before scrolling, or nil when the whole board shows (or isn't known yet).
    private var childFold: Int? {
        guard model.boardArea != .zero else { return nil }
        let visible = GridMetrics.visibleRows(in: model.boardArea, rows: board.rows, columns: columns, spacing: model.boardSpacing)
        // The board's own rows: the editor's spare empty row isn't on the child's screen at all.
        return visible < board.rows ? visible : nil
    }

    /// Folders a tile could move into: every board except this one and the folder the tile itself opens.
    private func destinations(for tile: Tile) -> [Board] {
        boards.filter { $0.id != board.id && $0.id != tile.linkedBoardID }
    }

    private func moveIntoFolder(_ tile: Tile, _ folder: Board) {
        let placed = model.store.moveToBoard(tile, folder)
        withAnimation {
            notice = EditNotice(
                text: placed ? String(localized: "Moved “\(tile.label)” into \(folder.name).")
                    : String(localized: "Moved “\(tile.label)” into \(folder.name). That folder is full, so the tile waits below it for a spot."),
                folderID: folder.id)
        }
    }

    @ViewBuilder
    private func slot(tile: Tile?, row: Int, column: Int, roomy: Bool) -> some View {
        Group {
            if let tile {
                EditTileCard(tile: tile,
                             onOpenFolder: tile.linkedBoardID.map { id in { openFolder(id) } },
                             onDropIntoFolder: tile.linkedBoardID.flatMap { id in boards.first { $0.id == id } }.map { folder in
                                 { droppedID in
                                     guard droppedID != tile.id, let dragged = (board.tiles ?? []).first(where: { $0.id == droppedID }) else { return false }
                                     moveIntoFolder(dragged, folder)
                                     return true
                                 }
                             })
                    .overlay { if model.editorHighlightID == tile.id { FinderGlow() } }
                    .task(id: model.editorHighlightID) {
                        // The ring fades after a few seconds.
                        guard model.editorHighlightID == tile.id else { return }
                        try? await Task.sleep(for: .seconds(4))
                        if model.editorHighlightID == tile.id { model.editorHighlightID = nil }
                    }
                    .onTapGesture { editor = TileEditorRequest(kind: .edit(tileID: tile.id)) }
                    .draggable(tile.id.uuidString)
                    .contextMenu {
                        Button("Edit tile", systemImage: "pencil") { editor = TileEditorRequest(kind: .edit(tileID: tile.id)) }
                        if let link = tile.linkedBoardID {
                            Button("Open folder", systemImage: "folder") { openFolder(link) }
                        }
                        let targets = destinations(for: tile)
                        if !targets.isEmpty {
                            Menu("Move to folder", systemImage: "folder.badge.gearshape") {
                                ForEach(targets) { folder in
                                    Button(folder.isHome ? String(localized: "\(folder.name) (Home)") : folder.name) { moveIntoFolder(tile, folder) }
                                }
                            }
                        }
                        Button("Duplicate", systemImage: "plus.square.on.square") {
                            if model.store.duplicate(tile)?.row == nil {
                                errorMessage = String(localized: "\(board.name) is full. The new copy is waiting below the board for a spot.")
                            }
                        }
                        Button(tile.isHidden ? "Show tile" : "Hide tile", systemImage: tile.isHidden ? "eye" : "eye.slash") {
                            model.store.setHidden(tile, !tile.isHidden)
                        }
                        Divider()
                        Button("Delete tile", systemImage: "trash", role: .destructive) { confirmDelete = tile }
                    }
                    .accessibilityHint("Opens the tile so you can change it. You can also drag it to a new spot.")
            } else {
                EmptySlot(row: row, column: column, roomy: roomy, add: { folder in add(row: row, column: column, folder: folder) })
            }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(UUID.init(uuidString:)),
                  let dragged = (board.tiles ?? []).first(where: { $0.id == id }) else { return false }
            model.store.move(dragged, to: row, column: column, on: board)
            return true
        }
    }

    /// A new tile or folder in this spot.
    private func add(row: Int, column: Int, folder: Bool) {
        editor = TileEditorRequest(kind: .new(boardID: board.id, row: row, column: column), startsAsFolder: folder)
    }
}

/// An empty spot: tap to add a tile here. Roomy spots also offer "Folder"; every spot has both in
/// its context menu.
private struct EmptySlot: View {
    let row: Int
    let column: Int
    let roomy: Bool
    let add: (_ folder: Bool) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Button {
                add(false)
            } label: {
                RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .foregroundStyle(Theme.ink.opacity(0.25))
                    .overlay {
                        Label("Tile", systemImage: "plus")
                            .font(.system(.headline, design: .rounded))
                            .foregroundStyle(Theme.ink.opacity(0.45))
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a tile here, row \(row + 1), column \(column + 1)")
            .accessibilityIdentifier("emptySlot.\(row).\(column)")

            if roomy {
                Button {
                    add(true)
                } label: {
                    Label("Folder", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.ink.opacity(0.55))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.ink.opacity(0.06), in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .accessibilityLabel("Add a folder here, row \(row + 1), column \(column + 1)")
            }
        }
        .contextMenu {
            Button("New tile here", systemImage: "plus.square") { add(false) }
            Button("New folder here", systemImage: "folder.badge.plus") { add(true) }
        }
    }
}

/// A dashed line across the editor where the child's screen ends; rows below it are reached by scrolling.
private struct FoldLine: View {
    var body: some View {
        ZStack(alignment: .trailing) {
            Rectangle()
                .stroke(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .frame(height: 2)
            Text("Scrolls below here")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Theme.editBand, in: .capsule)
                .offset(y: -12)
        }
        .foregroundStyle(Theme.ink.opacity(0.6))
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Your child scrolls to see the rows below here")
        .accessibilityIdentifier("scrollFold")
    }
}
