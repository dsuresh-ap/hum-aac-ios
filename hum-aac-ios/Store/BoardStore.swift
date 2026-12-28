// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import HumConfig

/// Every parent edit goes through here. It enforces the motor-plan rules and makes every change undoable.
///
/// - Only `move` and a parent's tile size change (`setColumns`) change a tile's position, and both
///   stamp `positionUpdatedAt`.
/// - Adding, hiding and deleting never shift other tiles.
/// - A board can only shrink if no tile would be cut off.
@MainActor
final class BoardStore {
    let context: ModelContext

    init(context: ModelContext) {
        self.context = context
        if context.undoManager == nil { context.undoManager = UndoManager() }
    }

    var undoManager: UndoManager? { context.undoManager }

    /// Runs `body` as one undo step named `name` ("Undo Add Tile") and saves.
    func change(_ name: LocalizedStringResource, _ body: () throws -> Void) rethrows {
        undoManager?.beginUndoGrouping()
        defer {
            // Save *inside* the group: SwiftData records undo steps when it processes changes, so a
            // save after closing the group would put this change into some other undo step.
            try? context.save()
            undoManager?.setActionName(String(localized: name))
            undoManager?.endUndoGrouping()
        }
        try body()
    }

    /// Runs `body` as one undo step, with `undo` as the way back instead of SwiftData's own record.
    /// SwiftData can't undo a delete properly: the object comes back without its board, so the tile is
    /// lost (BUGS.md, HUM-002). `undo` runs as a change of its own, so whatever it registers is the redo.
    ///
    /// Undo makes *new* objects with the old IDs. SwiftData's older undo steps still point at the deleted
    /// ones and would crash, so a change like this (not an undo or redo of one) forgets the older steps.
    func change(_ name: LocalizedStringResource, undo: @escaping @MainActor (BoardStore) -> Void, _ body: () throws -> Void) rethrows {
        guard let undoManager else {
            try body()
            try? context.save()
            return
        }
        if !undoManager.isUndoing && !undoManager.isRedoing { undoManager.removeAllActions() }
        undoManager.beginUndoGrouping()
        undoManager.disableUndoRegistration()
        defer {
            try? context.save()  // while registration is off, so SwiftData records nothing
            undoManager.enableUndoRegistration()
            undoManager.registerUndo(withTarget: self) { store in MainActor.assumeIsolated { undo(store) } }
            undoManager.setActionName(String(localized: name))
            undoManager.endUndoGrouping()
        }
        try body()
    }

    /// Runs `body` as one undo step whose Undo puts these tiles and boards back as they were and deletes
    /// whatever `body` made. Before iOS 27, SwiftData's own undo loses a tile's board when the change
    /// touched the board link, so the tile vanishes or the app crashes (BUGS.md, HUM-052).
    /// `redo` does the change again. Pictures and recordings are kept only for `mediaOf` (they can be big).
    /// Like any `change(_:undo:_:)`, it forgets older undo steps: SwiftData's own records of them don't
    /// survive this one on iOS 26 and earlier (a redo took an untouched tile off its board).
    func change(_ name: LocalizedStringResource, restoring tileIDs: Set<UUID>, boards boardIDs: Set<UUID>, mediaOf: Set<UUID> = [],
                redo: @escaping @MainActor (BoardStore) -> Void, _ body: () throws -> Void) rethrows {
        let (before, tilesBefore, boardsBefore) = stateBefore(tileIDs, boardIDs, mediaOf: mediaOf)
        // Only what `body` makes is deleted by Undo, not tiles that sync brings in later.
        let made = MadeIDs()
        try change(name, undo: { store in
            store.change(name, undo: redo) { store.restore(before, deleting: made) }
        }) {
            try body()
            made.tiles = Set(allTiles().map(\.id)).subtracting(tilesBefore)
            made.boards = Set(boards().map(\.id)).subtracting(boardsBefore)
        }
    }

    /// The given tiles and boards as they are now, and the IDs of every tile and board there is.
    /// Loading all tiles is slow (their photos come along), so this does it only once.
    private func stateBefore(_ tileIDs: Set<UUID>, _ boardIDs: Set<UUID>, mediaOf: Set<UUID>)
        -> (snapshot: Snapshot, tileIDs: Set<UUID>, boardIDs: Set<UUID>) {
        let (tiles, boards) = (allTiles(), boards())
        let snapshot = Snapshot(tiles: tiles.filter { tileIDs.contains($0.id) }.map { TileState($0, keepMedia: mediaOf.contains($0.id)) },
                                boards: boards.filter { boardIDs.contains($0.id) }.map(BoardState.init))
        return (snapshot, Set(tiles.map(\.id)), Set(boards.map(\.id)))
    }

    /// Every tile, photos and recordings included. Slow with many tiles: fetch only the ones you need if you can.
    private func allTiles() -> [Tile] { (try? context.fetch(FetchDescriptor<Tile>())) ?? [] }

    /// The folder tiles that open this board, on any board. Unsaved changes count.
    private func tiles(linkedTo boardID: UUID) -> [Tile] {
        let id: UUID? = boardID
        return (try? context.fetch(FetchDescriptor<Tile>(predicate: #Predicate { $0.linkedBoardID == id }))) ?? []
    }

    private func restore(_ snapshot: Snapshot, deleting made: MadeIDs) {
        let boardsByID = Dictionary(boards().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tiles = allTiles()
        let tilesByID = Dictionary(tiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Put things back first, so nothing that existed before is on a board that's about to go.
        for state in snapshot.boards { if let board = boardsByID[state.id] { state.apply(to: board) } }
        for state in snapshot.tiles { if let tile = tilesByID[state.id] { state.apply(to: tile, boards: boardsByID) } }
        for tile in tiles where made.tiles.contains(tile.id) { context.delete(tile) }
        for board in boardsByID.values where made.boards.contains(board.id) { context.delete(board) }
    }

    /// Saves changes that aren't an undo step of their own (converted pictures, phone spots), without
    /// leaving anything on the undo stack. Undo after an import must undo the import, not these.
    func withoutUndo(_ body: () -> Void) {
        undoManager?.disableUndoRegistration()
        body()
        try? context.save()
        undoManager?.enableUndoRegistration()
    }

    /// Forgets all undo steps (after first-run setup, so the starter board can't be undone away).
    func clearUndo() {
        undoManager?.removeAllActions()
    }

    func undo() {
        guard let undoManager, undoManager.canUndo else { return }
        undoManager.undo()
        try? context.save()
    }

    // MARK: Queries

    func boards() -> [Board] {
        (try? context.fetch(FetchDescriptor<Board>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// True if any board is a photo scene. Counts in the store, so no photo is loaded.
    var hasScenes: Bool {
        let scenes = FetchDescriptor<Board>(predicate: #Predicate { $0.photoData != nil && !$0.isHome })
        return ((try? context.fetchCount(scenes)) ?? 0) > 0
    }

    /// The board with this ID; the oldest, if sync made copies.
    func board(_ id: UUID) -> Board? {
        let descriptor = FetchDescriptor<Board>(predicate: #Predicate { $0.id == id }, sortBy: [SortDescriptor(\.createdAt)])
        return try? context.fetch(descriptor).first
    }

    /// The tile with this ID, if it still exists.
    func liveTile(_ id: UUID) -> Tile? {
        var descriptor = FetchDescriptor<Tile>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func tile(on board: Board, row: Int, column: Int) -> Tile? {
        board.placedTiles.first { $0.row == row && $0.column == column }
    }

    // MARK: Tiles

    /// The rows the editor shows: the board's own rows plus one spare row, so there's always room to add
    /// a tile. A tile put in the spare row makes the board one row taller (`growRows`).
    static func editorRows(_ board: Board) -> Int { min(board.rows + 1, HumValidator.rowRange.upperBound) }

    /// Makes `board` tall enough for a tile in `row`. Call inside the change that places the tile.
    private func growRows(_ board: Board, toFit row: Int) {
        if row >= board.rows { board.rows = min(row + 1, HumValidator.rowRange.upperBound) }
    }

    /// Adds a tile to an empty slot. Throws if the slot is taken (callers only offer empty slots).
    @discardableResult
    func addTile(to board: Board, row: Int, column: Int, label: String, spokenText: String) throws -> Tile {
        guard tile(on: board, row: row, column: column) == nil else { throw StoreError.slotTaken }
        let tile = Tile(label: label, spokenText: spokenText, row: row, column: column)
        change("Add Tile") {
            context.insert(tile)
            tile.board = board
            growRows(board, toFit: row)
            board.updatedAt = .now
        }
        return tile
    }

    /// Moves a tile to a slot. If another tile is there, the two swap. Both moves are explicit parent actions.
    func move(_ tile: Tile, to row: Int, column: Int, on board: Board) {
        guard row >= 0, column >= 0, row < Self.editorRows(board), column < board.columns else { return }
        if tile.row == row && tile.column == column && tile.board?.id == board.id { return }
        change("Move Tile") {
            let now = Date.now
            if let other = self.tile(on: board, row: row, column: column), other.id != tile.id {
                if tile.board?.id == board.id, let fromRow = tile.row, let fromColumn = tile.column {
                    other.row = fromRow
                    other.column = fromColumn
                } else {
                    // Coming from the "needs a spot" tray or another board: the other tile has nowhere
                    // to go, so it becomes unplaced instead of being pushed somewhere else.
                    other.row = nil
                    other.column = nil
                }
                other.positionUpdatedAt = now
            }
            tile.row = row
            tile.column = column
            if tile.board?.id != board.id { tile.area = nil }  // it was a place in the other board's photo
            tile.board = board
            tile.positionUpdatedAt = now
            growRows(board, toFit: row)
        }
    }

    /// The first empty spot, reading left to right, top to bottom. Nil when the board is full.
    func firstEmptySpot(on board: Board) -> (row: Int, column: Int)? {
        let taken = Set(board.placedTiles.map { "\($0.row!),\($0.column!)" })
        for row in 0..<board.rows {
            for column in 0..<board.columns where !taken.contains("\(row),\(column)") { return (row, column) }
        }
        return nil
    }

    /// Like `firstEmptySpot`, but a full board gets one more row. For a scene: its grid only gives the
    /// reading order (and what older versions show), so it can grow by itself. Nil at the most rows.
    func nextSpot(on board: Board) -> (row: Int, column: Int)? {
        firstEmptySpot(on: board) ?? (board.rows < HumValidator.rowRange.upperBound ? (board.rows, 0) : nil)
    }

    /// Moves a tile into another board (a folder), keeping its ID, photo and recording. Its old spot
    /// stays empty. It goes to the first empty spot there, or the "needs a spot" tray if the board is
    /// full. Nothing else moves. Returns true when it got a spot.
    @discardableResult
    func moveToBoard(_ tile: Tile, _ target: Board) -> Bool {
        guard tile.board?.id != target.id else { return tile.row != nil }
        let spot = firstEmptySpot(on: target)
        let (tileID, targetID) = (tile.id, target.id)
        let boardIDs = Set([tile.board?.id, target.id].compactMap { $0 })
        change("Move to Folder", restoring: [tileID], boards: boardIDs, redo: { store in
            guard let tile = store.liveTile(tileID), let target = store.board(targetID) else { return }
            store.moveToBoard(tile, target)
        }) {
            let now = Date.now
            tile.board?.updatedAt = now
            tile.area = nil  // it was a place in the other board's photo
            tile.board = target
            tile.row = spot?.row
            tile.column = spot?.column
            tile.positionUpdatedAt = now
            target.updatedAt = now
        }
        return spot != nil
    }

    /// Copies a tile (new ID, same words, picture, recording and color) into the first empty spot of
    /// its board, or the "needs a spot" tray when the board is full. Nothing else moves.
    @discardableResult
    func duplicate(_ tile: Tile) -> Tile? {
        guard let board = tile.board else { return nil }
        let spot = board.isScene ? nextSpot(on: board) : firstEmptySpot(on: board)
        let copy = Tile(label: tile.label, spokenText: tile.spokenText, row: spot?.row, column: spot?.column)
        change("Duplicate Tile") {
            context.insert(copy)
            copyDetails(of: tile, to: copy)
            if board.isScene { copy.area = tile.area.map(SceneEditing.nudged) }
            copy.board = board
            if let spot { growRows(board, toFit: spot.row) }
            board.updatedAt = .now
        }
        return copy
    }

    /// What a copied tile gets besides its words and spot: picture, recording, color and so on.
    private func copyDetails(of source: Tile, to copy: Tile) {
        copy.functionRaw = source.functionRaw
        copy.colorHex = source.colorHex
        copy.linkedBoardID = source.linkedBoardID
        copy.isHidden = source.isHidden
        copy.symbol = source.symbol
        copy.imageData = source.imageData
        copy.imageCredit = source.imageCredit
        copy.audioData = source.audioData
        copy.areaJSON = source.areaJSON
    }

    func setHidden(_ tile: Tile, _ hidden: Bool) {
        change(hidden ? "Hide Tile" : "Show Tile") {
            tile.isHidden = hidden
            tile.updatedAt = .now
        }
    }

    /// Deletes a tile. Its slot simply becomes empty; nothing else moves. Undo puts it back, with the
    /// same ID, spot, picture and recording.
    func delete(_ tile: Tile) {
        let saved = SavedTile(tile)
        change("Delete Tile", undo: { $0.restore(saved) }) { context.delete(tile) }
    }

    private func restore(_ saved: SavedTile) {
        guard let boardID = saved.boardID, let board = board(boardID) else { return }
        let tile = saved.make()
        change("Delete Tile", undo: { store in
            if let tile = store.liveTile(saved.id) { store.delete(tile) }
        }) {
            context.insert(tile)
            tile.board = board
            board.updatedAt = .now
        }
    }

    /// Saves edits from the tile editor as one undo step.
    ///
    /// A folder's board is named after its tile. If the parent renames the tile and the board still has
    /// the tile's old name, the board is renamed with it, so the folder title the child sees matches.
    /// `newFolderName` also makes a new folder board for the tile, in the same undo step (or in one of its
    /// own, when the edit replaces the picture or recording).
    func update(_ tile: Tile, newFolderName: String? = nil, rows: Int = 3, columns: Int = 3, _ edit: @escaping (Tile) -> Void) {
        if let edited = replacesMedia(of: tile, edit) {
            replaceMedia(of: tile, linkedAfter: edited.linkedBoardID, edit)
            if let newFolderName {
                change("New Folder") { addLinkedFolder(to: tile, named: newFolderName, rows: rows, columns: columns) }
            }
            return
        }
        change("Edit Tile") {
            apply(edit, to: tile)
            if let newFolderName { addLinkedFolder(to: tile, named: newFolderName, rows: rows, columns: columns) }
        }
    }

    private func apply(_ edit: (Tile) -> Void, to tile: Tile) {
        let oldLabel = tile.label
        edit(tile)
        if let id = tile.linkedBoardID, oldLabel != tile.label, let folder = board(id),
           folder.name.localizedCaseInsensitiveCompare(oldLabel) == .orderedSame, !tile.label.isEmpty {
            folder.name = Self.folderName(from: tile.label)
            folder.updatedAt = .now
        }
        tile.updatedAt = .now
        tile.board?.updatedAt = .now
    }

    private func addLinkedFolder(to tile: Tile, named name: String, rows: Int, columns: Int) {
        let folder = Board(name: name, rows: rows, columns: columns, isHome: false)
        context.insert(folder)
        tile.linkedBoardID = folder.id
    }

    /// SwiftData's undo keeps the new picture or recording when it replaced another, and one that was
    /// removed stays lost. So Undo puts the tile back itself, along with the boards the edit can touch.
    private func replaceMedia(of tile: Tile, linkedAfter: UUID?, _ edit: @escaping (Tile) -> Void) {
        let boards = Set([tile.board?.id, tile.linkedBoardID, linkedAfter].compactMap { $0 }).compactMap(board)
        let (tileBefore, boardsBefore) = (TileState(tile, keepMedia: true), boards.map(BoardState.init))
        let tileID = tile.id
        change("Edit Tile", undo: { store in
            guard let tile = store.liveTile(tileID) else { return }
            store.change("Edit Tile", undo: { store in
                guard let tile = store.liveTile(tileID) else { return }
                store.replaceMedia(of: tile, linkedAfter: linkedAfter, edit)
            }) {
                let boards = boardsBefore.compactMap { state in store.board(state.id).map { (state, $0) } }
                for (state, board) in boards { state.apply(to: board) }
                tileBefore.apply(to: tile, boards: Dictionary(uniqueKeysWithValues: boards.map { ($0.id, $1) }))
            }
        }) {
            apply(edit, to: tile)
        }
    }

    /// The tile as `edit` would leave it, if SwiftData can't be trusted to undo what that does to its
    /// picture or recording. Else nil, and older undo steps are kept.
    private func replacesMedia(of tile: Tile, _ edit: (Tile) -> Void) -> SavedTile? {
        let (image, audio) = (tile.imageData, tile.audioData)
        let draft = SavedTile(tile).make()  // never inserted, so nothing is saved
        edit(draft)
        // From iOS 27 on, SwiftData does undo adding a first picture. iOS 18 forgets it after a redo.
        var undoesAdding = false
        if #available(iOS 27, macOS 27, *) { undoesAdding = true }
        let replaced = (draft.imageData != image && !(image == nil && undoesAdding))
            || (draft.audioData != audio && !(audio == nil && undoesAdding))
        return replaced ? SavedTile(draft) : nil
    }

    /// Adds a new tile from the tile editor, and its folder board if asked. One undo step.
    @discardableResult
    func addTile(to board: Board, row: Int, column: Int, newFolderName: String? = nil,
                 rows: Int = 3, columns: Int = 3, _ edit: (Tile) -> Void) -> Tile {
        let tile = Tile(label: "", spokenText: "", row: row, column: column)
        change(newFolderName == nil ? "Add Tile" : "New Folder") {
            context.insert(tile)
            tile.board = board
            growRows(board, toFit: row)
            edit(tile)
            if let newFolderName {
                addLinkedFolder(to: tile, named: newFolderName, rows: rows, columns: columns)
            }
            board.updatedAt = .now
        }
        return tile
    }

    /// Makes a folder and a tile on `host` that opens it, in the first empty spot (or the "needs a spot"
    /// tray when `host` is full). One undo step.
    @discardableResult
    func addFolder(named name: String, on host: Board, rows: Int, columns: Int) -> Board {
        let spot = firstEmptySpot(on: host)
        let folder = Board(name: name, rows: rows, columns: columns, isHome: false)
        change("New Folder") {
            context.insert(folder)
            let tile = Tile(label: name, spokenText: "", row: spot?.row, column: spot?.column)
            context.insert(tile)
            tile.board = host
            tile.linkedBoardID = folder.id
            tile.symbol = EmojiSuggester.suggestion(label: name, spokenText: "") ?? "📁"
            host.updatedAt = .now
        }
        return folder
    }

    // MARK: Photo scenes

    /// Makes a photo scene and a folder tile on `host` that opens it, with the photo as its picture. The
    /// tile goes where `addFolder` puts it. One undo step of its own: SwiftData's redo forgets the photo.
    /// `id` and `tileID` are for that redo.
    @discardableResult
    func addScene(named name: String, photo: Data, on host: Board, columns: Int, id: UUID = UUID(), tileID: UUID = UUID()) -> Board {
        let spot = firstEmptySpot(on: host)
        let hostID = host.id
        let scene = Board(id: id, name: name, rows: columns == 1 ? 2 : 1, columns: columns, isHome: false)
        change("New Photo Scene", restoring: [], boards: [hostID], redo: { store in
            guard let host = store.board(hostID) else { return }
            store.addScene(named: name, photo: photo, on: host, columns: columns, id: id, tileID: tileID)
        }) {
            context.insert(scene)
            scene.photoData = photo
            let tile = Tile(id: tileID, label: name, spokenText: "", row: spot?.row, column: spot?.column)
            context.insert(tile)
            tile.board = host
            tile.linkedBoardID = scene.id
            tile.symbol = EmojiSuggester.suggestion(label: name, spokenText: "") ?? "📁"
            tile.imageData = ImageProcessing.tileImageData(from: photo)
            host.updatedAt = .now
        }
        return scene
    }

    /// Changes a scene's photo. The areas stay. SwiftData can't undo a replaced picture (see
    /// `replaceMedia`), so Undo puts the old photo back itself.
    func setScenePhoto(_ photo: Data?, of scene: Board) {
        let (id, before) = (scene.id, scene.photoData)
        change("Change Photo", undo: { store in
            if let scene = store.board(id) { store.setScenePhoto(before, of: scene) }
        }) {
            scene.photoData = photo
            scene.updatedAt = .now
        }
    }

    func setHideOutlines(_ hide: Bool, of scene: Board) {
        change(hide ? "Hide Outlines" : "Show Outlines") {
            scene.hideOutlines = hide
            scene.updatedAt = .now
        }
    }

    /// Moves or resizes a tile's area, or puts the tile in the photo. A tile without a spot on the grid gets
    /// one. False when there is no spot left.
    ///
    /// A drag changes only the tile, never its board too: SwiftData's undo of a change to both can lose the
    /// tile's board (about every second time). So a tile that needs a spot has its own undo, because the
    /// board may grow.
    @discardableResult
    func setArea(_ area: HumArea, of tile: Tile) -> Bool {
        guard let board = tile.board else { return false }
        if tile.row != nil && tile.column != nil {
            change("Change Area") {
                tile.area = area
                tile.updatedAt = .now
            }
            return true
        }
        guard let spot = nextSpot(on: board) else { return false }
        let id = tile.id
        change("Put in Photo", restoring: [id], boards: [board.id], redo: { store in
            if let tile = store.liveTile(id) { store.setArea(area, of: tile) }
        }) {
            let now = Date.now
            tile.area = area
            tile.updatedAt = now
            (tile.row, tile.column) = (spot.row, spot.column)
            tile.positionUpdatedAt = now
            growRows(board, toFit: spot.row)
            board.updatedAt = now
        }
        return true
    }

    /// "snack" → "Snack": a folder title from a tile label.
    static func folderName(from label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return String(localized: "New folder") }
        return first.uppercased() + trimmed.dropFirst()
    }

    // MARK: Boards

    @discardableResult
    func createBoard(name: String, rows: Int, columns: Int) -> Board {
        let board = Board(name: name, rows: rows, columns: columns, isHome: boards().isEmpty)
        change("New Board") { context.insert(board) }
        return board
    }

    /// Renames a board. Folder tiles that open it and still show its old name get the new name too,
    /// so the child sees the same word on the tile and at the top of the folder.
    func rename(_ board: Board, to name: String) {
        change("Rename Board") {
            let oldName = board.name
            board.name = name
            board.updatedAt = .now
            for tile in tiles(linkedTo: board.id)
            where tile.label.localizedCaseInsensitiveCompare(oldName) == .orderedSame {
                tile.label = name
                tile.updatedAt = .now
            }
        }
    }

    /// Not for a photo scene: Home is always a grid.
    func setHome(_ board: Board) {
        guard !board.isScene else { return }
        change("Set Home Board") {
            for other in boards() { other.isHome = (other.id == board.id) }
        }
    }

    /// Copies a board with new IDs. Tiles keep the same positions as the original.
    @discardableResult
    func duplicate(_ board: Board) -> Board {
        let copy = Board(name: String(localized: "\(board.name) copy", comment: "The name of a copied board."), rows: board.rows, columns: board.columns)
        change("Duplicate Board") {
            context.insert(copy)
            copy.photoData = board.photoData
            copy.hideOutlines = board.hideOutlines
            for source in board.tiles ?? [] {
                let tile = Tile(label: source.label, spokenText: source.spokenText, row: source.row, column: source.column)
                context.insert(tile)
                copyDetails(of: source, to: tile)
                tile.board = copy
            }
        }
        return copy
    }

    /// Deletes a board and its tiles. Tiles elsewhere that opened it keep speaking; their link is cleared.
    func delete(_ board: Board) throws {
        if board.isHome && boards().count > 1 { throw StoreError.cannotDeleteHome }
        let saved = SavedBoard(board)
        let folderTiles = tiles(linkedTo: board.id)
        let links = folderTiles.map(\.id)
        change("Delete Board", undo: { $0.restore(saved, links: links) }) {
            for tile in folderTiles { tile.linkedBoardID = nil }
            context.delete(board)
        }
    }

    private func restore(_ saved: SavedBoard, links: [UUID]) {
        change("Delete Board", undo: { store in
            if let board = store.board(saved.id) { try? store.delete(board) }
        }) {
            let board = Board(id: saved.id, name: saved.name, rows: saved.rows, columns: saved.columns, isHome: saved.isHome)
            board.createdAt = saved.createdAt
            board.photoData = saved.photoData
            board.hideOutlines = saved.hideOutlines
            board.extraJSON = saved.extraJSON
            context.insert(board)
            for savedTile in saved.tiles {
                let tile = savedTile.make()
                context.insert(tile)
                tile.board = board
            }
            for id in links { liveTile(id)?.linkedBoardID = saved.id }
        }
    }

    /// Tiles that would fall outside a smaller grid. Empty means the resize is safe.
    func tilesCutOff(_ board: Board, rows: Int, columns: Int) -> [Tile] {
        board.placedTiles.filter { ($0.row ?? 0) >= rows || ($0.column ?? 0) >= columns }
    }

    /// Changes the grid size without moving any tile (first run, fixtures). It's refused if tiles would be
    /// cut off; a parent's change goes through `setColumns` instead, which never cuts tiles off.
    func resize(_ board: Board, rows: Int, columns: Int) throws {
        let rows = min(max(rows, 1), HumValidator.rowRange.upperBound)
        let columns = min(max(columns, 1), HumValidator.columnRange.upperBound)
        guard rows * columns >= 2 else { throw StoreError.tooSmall }
        let cut = tilesCutOff(board, rows: rows, columns: columns)
        guard cut.isEmpty else { throw StoreError.wouldCutOff(cut.map(\.label)) }
        change("Change Grid Size") {
            board.rows = rows
            board.columns = columns
            board.updatedAt = .now
        }
    }

    /// Where every placed tile goes when `board` becomes `columns` wide, keeping reading order: left to
    /// right, top to bottom, with empty spots kept as gaps, and the rows that needs.
    ///
    /// If keeping the gaps would need more than the maximum rows, the tiles close up instead (same order).
    func reflowedSpots(_ board: Board, columns: Int) -> (spots: [UUID: (row: Int, column: Int)], rows: Int) {
        let tiles = board.placedTiles.sorted { ($0.row!, $0.column!) < ($1.row!, $1.column!) }
        guard columns != board.columns else {
            let spots = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, (row: $0.row!, column: $0.column!)) })
            return (spots, (tiles.map { $0.row! }.max() ?? -1) + 1)
        }
        var indices = tiles.map { $0.row! * board.columns + $0.column! }
        if let last = indices.last, last / columns >= HumValidator.rowRange.upperBound {
            indices = Array(indices.indices)
        }
        var spots: [UUID: (row: Int, column: Int)] = [:]
        for (tile, index) in zip(tiles, indices) { spots[tile.id] = (index / columns, index % columns) }
        return (spots, indices.last.map { $0 / columns + 1 } ?? 0)
    }

    /// The fewest columns that still fit every placed tile within the maximum rows.
    func minimumColumns(_ board: Board) -> Int {
        let count = board.placedTiles.count
        let maxRows = HumValidator.rowRange.upperBound
        return max(1, (count + maxRows - 1) / maxRows)
    }

    /// Changes how many tiles go across, from the parent's tile size slider. One undo step.
    ///
    /// Tiles re-flow in reading order (`reflowedSpots`): the order the child knows stays the same, and the
    /// board gets exactly the rows its tiles need. Nothing is cut off and nothing goes to the tray.
    func setColumns(_ board: Board, _ columns: Int) {
        let columns = min(max(columns, minimumColumns(board)), HumValidator.columnRange.upperBound)
        let (spots, needed) = reflowedSpots(board, columns: columns)
        // At least 2 spots, and at least one row.
        let rows = min(max(needed, columns == 1 ? 2 : 1), HumValidator.rowRange.upperBound)
        change("Change Tile Size") {
            let now = Date.now
            for tile in board.placedTiles {
                guard let spot = spots[tile.id], spot.row != tile.row || spot.column != tile.column else { continue }
                tile.row = spot.row
                tile.column = spot.column
                tile.positionUpdatedAt = now
            }
            board.rows = rows
            board.columns = columns
            board.updatedAt = now
        }
    }

    /// Makes a new board and turns `tile` into a folder that opens it. One undo step.
    @discardableResult
    func makeFolder(named name: String, for tile: Tile, rows: Int, columns: Int) -> Board {
        let board = Board(name: name, rows: rows, columns: columns, isHome: false)
        change("New Folder") {
            context.insert(board)
            tile.linkedBoardID = board.id
            tile.updatedAt = .now
        }
        return board
    }
}

/// Everything about a deleted tile, so Undo can make it again.
struct SavedTile {
    var id: UUID
    var boardID: UUID?
    var label, spokenText: String
    var functionRaw, colorHex, symbol: String?
    var linkedBoardID: UUID?
    var isHidden: Bool
    var row, column: Int?
    var positionUpdatedAt, createdAt: Date
    var imageData, audioData, areaJSON, extraJSON: Data?
    var imageCredit: String?

    @MainActor
    init(_ tile: Tile) {
        id = tile.id
        boardID = tile.board?.id
        label = tile.label
        spokenText = tile.spokenText
        functionRaw = tile.functionRaw
        colorHex = tile.colorHex
        symbol = tile.symbol
        linkedBoardID = tile.linkedBoardID
        isHidden = tile.isHidden
        row = tile.row
        column = tile.column
        positionUpdatedAt = tile.positionUpdatedAt
        createdAt = tile.createdAt
        imageData = tile.imageData
        imageCredit = tile.imageCredit
        audioData = tile.audioData
        areaJSON = tile.areaJSON
        extraJSON = tile.extraJSON
    }

    @MainActor
    func make() -> Tile {
        let tile = Tile(id: id, label: label, spokenText: spokenText, row: row, column: column)
        tile.functionRaw = functionRaw
        tile.colorHex = colorHex
        tile.symbol = symbol
        tile.linkedBoardID = linkedBoardID
        tile.isHidden = isHidden
        tile.positionUpdatedAt = positionUpdatedAt
        tile.createdAt = createdAt
        tile.imageData = imageData
        tile.imageCredit = imageCredit
        tile.audioData = audioData
        tile.areaJSON = areaJSON
        tile.extraJSON = extraJSON
        return tile
    }
}

/// Everything about a deleted board and its tiles.
struct SavedBoard {
    var id: UUID
    var name: String
    var rows, columns: Int
    var isHome: Bool
    var createdAt: Date
    var photoData: Data?
    var hideOutlines: Bool
    var extraJSON: Data?
    var tiles: [SavedTile]

    @MainActor
    init(_ board: Board) {
        id = board.id
        name = board.name
        rows = board.rows
        columns = board.columns
        isHome = board.isHome
        createdAt = board.createdAt
        photoData = board.photoData
        hideOutlines = board.hideOutlines
        extraJSON = board.extraJSON
        tiles = (board.tiles ?? []).map(SavedTile.init)
    }
}

/// Tiles and boards as they were before a change, for `BoardStore.change(_:restoring:boards:mediaOf:redo:_:)`.
private struct Snapshot {
    let tiles: [TileState]
    let boards: [BoardState]
}

/// What a change made, filled in once it has run. Undo deletes these.
private final class MadeIDs {
    var tiles: Set<UUID> = []
    var boards: Set<UUID> = []
}

private struct TileState {
    let id: UUID, boardID: UUID?
    let label: String, spokenText: String, functionRaw: String?, colorHex: String?
    let linkedBoardID: UUID?, isHidden: Bool, symbol: String?, areaJSON: Data?, extraJSON: Data?
    let row: Int?, column: Int?, positionUpdatedAt: Date
    let updatedAt: Date
    let media: (image: Data?, credit: String?, audio: Data?)?

    init(_ tile: Tile, keepMedia: Bool) {
        id = tile.id; boardID = tile.board?.id
        label = tile.label; spokenText = tile.spokenText; functionRaw = tile.functionRaw; colorHex = tile.colorHex
        linkedBoardID = tile.linkedBoardID; isHidden = tile.isHidden; symbol = tile.symbol
        areaJSON = tile.areaJSON; extraJSON = tile.extraJSON
        row = tile.row; column = tile.column; positionUpdatedAt = tile.positionUpdatedAt
        updatedAt = tile.updatedAt
        media = keepMedia ? (tile.imageData, tile.imageCredit, tile.audioData) : nil
    }

    func apply(to tile: Tile, boards: [UUID: Board]) {
        if tile.board?.id != boardID { tile.board = boardID.flatMap { boards[$0] } }
        tile.label = label; tile.spokenText = spokenText; tile.functionRaw = functionRaw; tile.colorHex = colorHex
        tile.linkedBoardID = linkedBoardID; tile.isHidden = isHidden; tile.symbol = symbol
        tile.areaJSON = areaJSON; tile.extraJSON = extraJSON
        tile.row = row; tile.column = column; tile.positionUpdatedAt = positionUpdatedAt
        tile.updatedAt = updatedAt
        if let media { tile.imageData = media.image; tile.imageCredit = media.credit; tile.audioData = media.audio }
    }
}

private struct BoardState {
    let id: UUID, name: String, rows: Int, columns: Int, isHome: Bool, extraJSON: Data?, updatedAt: Date
    let photoData: Data?, hideOutlines: Bool

    init(_ board: Board) {
        id = board.id; name = board.name; rows = board.rows; columns = board.columns
        isHome = board.isHome; extraJSON = board.extraJSON; updatedAt = board.updatedAt
        photoData = board.photoData; hideOutlines = board.hideOutlines
    }

    func apply(to board: Board) {
        board.name = name; board.rows = rows; board.columns = columns
        board.isHome = isHome; board.extraJSON = extraJSON; board.updatedAt = updatedAt
        if board.photoData != photoData { board.photoData = photoData }
        board.hideOutlines = hideOutlines
    }
}

enum StoreError: LocalizedError, Equatable {
    case slotTaken
    case cannotDeleteHome
    case tooSmall
    case wouldCutOff([String])

    var errorDescription: String? {
        switch self {
        case .slotTaken: return String(localized: "That spot already has a tile.")
        case .cannotDeleteHome: return String(localized: "This is the Home board. Choose another Home board first, then delete this one.")
        case .tooSmall: return String(localized: "A board needs at least 2 spots.")
        case .wouldCutOff(let labels):
            let names = labels.prefix(3).map { String(localized: "“\($0)”", comment: "Words in quotes.") }
            if labels.count > 3 {
                return String(localized: "The board can't get smaller yet. \(names.formatted(.list(type: .and))) and others wouldn't fit. Move or remove those tiles first, so nothing moves by itself.")
            }
            return String(localized: "The board can't get smaller yet. \(names.formatted(.list(type: .and))) wouldn't fit. Move or remove those tiles first, so nothing moves by itself.")
        }
    }
}
