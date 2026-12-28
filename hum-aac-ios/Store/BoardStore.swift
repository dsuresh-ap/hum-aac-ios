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

    /// Hum's own. SwiftData's undo is off: it can take a tile off its board, forget pictures, or crash
    /// (BUGS.md, HUM-002, HUM-052, HUM-057).
    let undoManager: UndoManager? = UndoManager()

    init(context: ModelContext) {
        self.context = context
        context.undoManager = nil
    }

    /// Runs `body` as one undo step named `name` ("Undo Add Tile") and saves.
    ///
    /// List every tile and board that `body` changes in `tiles` and `boards`: Undo puts those back as they
    /// were, and deletes what `body` made. `UndoTests` fails if one is missing. `media` also keeps the
    /// pictures and recordings, for a change that replaces them (they can be big).
    ///
    /// Steps hold IDs, never objects, so they still work after a delete made the objects anew.
    func change(_ name: LocalizedStringResource, tiles: [Tile] = [], boards: [Board] = [], media: Bool = false, _ body: () -> Void) {
        let before = Snapshot(tiles: tiles.map { TileState($0, keepMedia: media) }, boards: boards.map { BoardState($0, keepPhoto: media) })
        let waiting = Set(context.insertedModelsArray.map(\.persistentModelID))
        let made = MadeIDs()
        record(name, undo: { $0.goBack(name, to: before, deleting: made) }) {
            body()
            let new = context.insertedModelsArray.filter { !waiting.contains($0.persistentModelID) }
            made.tiles = Set(new.compactMap { ($0 as? Tile)?.id })
            made.boards = Set(new.compactMap { ($0 as? Board)?.id })
        }
    }

    /// Undoes a `change`. What it deletes is kept for Redo.
    private func goBack(_ name: LocalizedStringResource, to before: Snapshot, deleting made: MadeIDs) {
        let after = Snapshot(tiles: before.tiles.compactMap { state in liveTile(state.id).map { TileState($0, keepMedia: state.media != nil) } },
                             boards: before.boards.compactMap { state in board(state.id).map { BoardState($0, keepPhoto: state.photo != nil) } })
        let madeBoards = made.boards.compactMap(board)
        // Tiles on a board that goes too are saved with it.
        let madeTiles = made.tiles.compactMap(liveTile).filter { tile in !made.boards.contains { $0 == tile.board?.id } }
        let (savedBoards, savedTiles) = (madeBoards.map(SavedBoard.init), madeTiles.map(SavedTile.init))
        record(name, undo: { $0.goForward(name, to: after, making: savedBoards, savedTiles, before: before, made: made) }) {
            apply(before)
            for tile in madeTiles { context.delete(tile) }
            for board in madeBoards { context.delete(board) }
        }
    }

    /// Redoes a `change`, with the same IDs.
    private func goForward(_ name: LocalizedStringResource, to after: Snapshot, making boards: [SavedBoard], _ tiles: [SavedTile],
                           before: Snapshot, made: MadeIDs) {
        record(name, undo: { $0.goBack(name, to: before, deleting: made) }) {
            for saved in boards { insert(saved) }
            for saved in tiles {
                guard let id = saved.boardID, let board = board(id) else { continue }  // its board is gone
                insert(saved, on: board)
            }
            apply(after)
        }
    }

    private func insert(_ saved: SavedTile, on board: Board) {
        let tile = saved.make()
        context.insert(tile)
        tile.board = board
    }

    private func insert(_ saved: SavedBoard) {
        let board = saved.make()
        context.insert(board)
        for tile in saved.tiles { insert(tile, on: board) }
    }

    /// Puts tiles and boards back as they were. One that is gone (deleted on another device) stays gone.
    private func apply(_ snapshot: Snapshot) {
        for state in snapshot.boards { if let board = board(state.id) { state.apply(to: board) } }
        let boardIDs = Set(snapshot.tiles.compactMap(\.boardID))
        let boards = Dictionary(uniqueKeysWithValues: boardIDs.compactMap { id in board(id).map { (id, $0) } })
        for state in snapshot.tiles { if let tile = liveTile(state.id) { state.apply(to: tile, boards: boards) } }
    }

    /// Runs `body` as one undo step, with `undo` as the way back, for deletes and imports. `undo` runs as a
    /// change of its own, so whatever it registers is the redo.
    ///
    /// A change like this (not an undo or redo of one) forgets the older steps.
    func change(_ name: LocalizedStringResource, undo: @escaping @MainActor (BoardStore) -> Void, _ body: () throws -> Void) rethrows {
        if let undoManager, !undoManager.isUndoing && !undoManager.isRedoing { undoManager.removeAllActions() }
        try record(name, undo: undo, body)
    }

    /// Runs `body`, saves, and puts one step on the undo stack.
    private func record(_ name: LocalizedStringResource, undo: @escaping @MainActor (BoardStore) -> Void, _ body: () throws -> Void) rethrows {
        undoManager?.beginUndoGrouping()
        defer {
            try? context.save()
            undoManager?.registerUndo(withTarget: self) { store in MainActor.assumeIsolated { undo(store) } }
            undoManager?.setActionName(String(localized: name))
            undoManager?.endUndoGrouping()
        }
        try body()
    }

    /// For a merge import: Undo puts these tiles and boards back as they were and deletes whatever `body`
    /// made, and `redo` does the change again, so the imported pictures aren't kept a second time.
    /// Pictures and recordings are kept only for `mediaOf`. Like any `change(_:undo:_:)`, it forgets older
    /// undo steps.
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
                                boards: boards.filter { boardIDs.contains($0.id) }.map { BoardState($0) })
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
        body()
        try? context.save()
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
        change("Add Tile", boards: [board]) {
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
        let other = self.tile(on: board, row: row, column: column)
        change("Move Tile", tiles: [tile, other].compactMap { $0 }, boards: distinct([tile.board, board])) {
            let now = Date.now
            if let other, other.id != tile.id {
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
        change("Move to Folder", tiles: [tile], boards: distinct([tile.board, target])) {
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
        change("Duplicate Tile", boards: [board]) {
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
        change(hidden ? "Hide Tile" : "Show Tile", tiles: [tile]) {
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
        change("Delete Tile", undo: { store in
            if let tile = store.liveTile(saved.id) { store.delete(tile) }
        }) {
            insert(saved, on: board)
            board.updatedAt = .now
        }
    }

    /// The boards a change touches, each once.
    private func distinct(_ boards: [Board?]) -> [Board] {
        var seen: Set<UUID> = []
        return boards.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    /// Saves edits from the tile editor as one undo step.
    ///
    /// A folder's board is named after its tile. If the parent renames the tile and the board still has
    /// the tile's old name, the board is renamed with it, so the folder title the child sees matches.
    /// `newFolderName` also makes a new folder board for the tile, in the same undo step.
    func update(_ tile: Tile, newFolderName: String? = nil, rows: Int = 3, columns: Int = 3, _ edit: @escaping (Tile) -> Void) {
        // Tried on a copy first, to see which folder it can rename and whether a picture changes.
        let draft = SavedTile(tile).make()  // never inserted, so nothing is saved
        edit(draft)
        let media = draft.imageData != tile.imageData || draft.audioData != tile.audioData || draft.imageCredit != tile.imageCredit
        change("Edit Tile", tiles: [tile], boards: distinct([tile.board, draft.linkedBoardID.flatMap(board)]), media: media) {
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

    /// Adds a new tile from the tile editor, and its folder board if asked. One undo step.
    @discardableResult
    func addTile(to board: Board, row: Int, column: Int, newFolderName: String? = nil,
                 rows: Int = 3, columns: Int = 3, _ edit: (Tile) -> Void) -> Tile {
        let tile = Tile(label: "", spokenText: "", row: row, column: column)
        change(newFolderName == nil ? "Add Tile" : "New Folder", boards: [board]) {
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
        change("New Folder", boards: [host]) {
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
    /// tile goes where `addFolder` puts it. One undo step.
    @discardableResult
    func addScene(named name: String, photo: Data, on host: Board, columns: Int) -> Board {
        let spot = firstEmptySpot(on: host)
        let scene = Board(name: name, rows: columns == 1 ? 2 : 1, columns: columns, isHome: false)
        change("New Photo Scene", boards: [host]) {
            context.insert(scene)
            scene.photoData = photo
            let tile = Tile(label: name, spokenText: "", row: spot?.row, column: spot?.column)
            context.insert(tile)
            tile.board = host
            tile.linkedBoardID = scene.id
            tile.symbol = EmojiSuggester.suggestion(label: name, spokenText: "") ?? "📁"
            tile.imageData = ImageProcessing.tileImageData(from: photo)
            host.updatedAt = .now
        }
        return scene
    }

    /// Changes a scene's photo. The areas stay.
    func setScenePhoto(_ photo: Data?, of scene: Board) {
        change("Change Photo", boards: [scene], media: true) {
            scene.photoData = photo
            scene.updatedAt = .now
        }
    }

    func setHideOutlines(_ hide: Bool, of scene: Board) {
        change(hide ? "Hide Outlines" : "Show Outlines", boards: [scene]) {
            scene.hideOutlines = hide
            scene.updatedAt = .now
        }
    }

    /// Moves or resizes a tile's area, or puts the tile in the photo. A tile without a spot on the grid gets
    /// one. False when there is no spot left.
    @discardableResult
    func setArea(_ area: HumArea, of tile: Tile) -> Bool {
        guard let board = tile.board else { return false }
        let isPlaced = tile.row != nil && tile.column != nil
        let spot = isPlaced ? nil : nextSpot(on: board)
        guard isPlaced || spot != nil else { return false }
        change(isPlaced ? "Change Area" : "Put in Photo", tiles: [tile], boards: [board]) {
            let now = Date.now
            tile.area = area
            tile.updatedAt = now
            if let spot {
                (tile.row, tile.column) = (spot.row, spot.column)
                tile.positionUpdatedAt = now
                growRows(board, toFit: spot.row)
                board.updatedAt = now
            }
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
        let oldName = board.name
        let folderTiles = tiles(linkedTo: board.id)
            .filter { $0.label.localizedCaseInsensitiveCompare(oldName) == .orderedSame }
        change("Rename Board", tiles: folderTiles, boards: [board]) {
            board.name = name
            board.updatedAt = .now
            for tile in folderTiles {
                tile.label = name
                tile.updatedAt = .now
            }
        }
    }

    /// Not for a photo scene: Home is always a grid.
    func setHome(_ board: Board) {
        guard !board.isScene else { return }
        let all = boards()
        change("Set Home Board", boards: all) {
            for other in all { other.isHome = (other.id == board.id) }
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
            insert(saved)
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
        change("Change Grid Size", boards: [board]) {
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
        change("Change Tile Size", tiles: board.placedTiles, boards: [board]) {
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
        change("New Folder", tiles: [tile]) {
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

    /// The board without its tiles.
    @MainActor
    func make() -> Board {
        let board = Board(id: id, name: name, rows: rows, columns: columns, isHome: isHome)
        board.createdAt = createdAt
        board.photoData = photoData
        board.hideOutlines = hideOutlines
        board.extraJSON = extraJSON
        return board
    }
}

/// Tiles and boards as they were before (or after) a change.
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
    let hideOutlines: Bool
    /// Only when the change can replace it: it can be big.
    let photo: Data??

    init(_ board: Board, keepPhoto: Bool = true) {
        id = board.id; name = board.name; rows = board.rows; columns = board.columns
        isHome = board.isHome; extraJSON = board.extraJSON; updatedAt = board.updatedAt
        hideOutlines = board.hideOutlines
        photo = keepPhoto ? .some(board.photoData) : nil
    }

    func apply(to board: Board) {
        board.name = name; board.rows = rows; board.columns = columns
        board.isHome = isHome; board.extraJSON = extraJSON; board.updatedAt = updatedAt
        if let photo, board.photoData != photo { board.photoData = photo }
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
