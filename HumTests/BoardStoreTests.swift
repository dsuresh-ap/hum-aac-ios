// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import Testing
@testable import Hum

/// Board edits not covered elsewhere: the tray, whole boards, re-flowing at the row limit, and what a
/// refused edit says. Each change is one undo step, and undo is checked on iOS 18 too (HUM-052).
@MainActor
@Suite("Board store")
struct BoardStoreTests {
    /// A tile waiting below the board, dropped on a taken spot: it takes the spot and the tile that was
    /// there waits below instead (nothing else is pushed). One Undo puts both back.
    @Test func aWaitingTileDroppedOnATakenSpot() throws {
        let model = makeModel()
        let home = model.home
        let waiting = Tile(label: "waiting", spokenText: "Wait for me!", row: nil, column: nil)
        model.context.insert(waiting)
        waiting.board = home
        try model.context.save()
        model.store.clearUndo()
        model.endEvent()
        let before = model.layout(home)
        let target = try #require(model.store.tile(on: home, row: 0, column: 0))

        model.store.move(waiting, to: 0, column: 0, on: home)
        model.endEvent()

        var expected = before
        expected["0,0"] = "waiting"
        #expect(model.layout(home) == expected)
        #expect(target.row == nil && target.column == nil)
        #expect(target.board?.id == home.id, "it waits below the same board")

        model.store.undo()
        #expect(model.layout(home) == before)
        #expect(waiting.row == nil && waiting.board?.id == home.id)
    }

    /// Undo and Redo bring back the picture, its credit and the recording with the words, whether they were
    /// added, replaced or removed.
    @Test(arguments: [(true, true), (false, true), (true, false)])
    func undoingATileEditBringsBackItsPictureAndRecording(had: Bool, gets: Bool) throws {
        // Big enough that SwiftData keeps them in files of their own.
        func media(_ byte: UInt8) -> Data { Data(repeating: byte, count: 300_000) }
        let model = makeModel()
        let tile = try #require(model.home.placedTiles.first)
        let id = tile.id
        func set(_ tile: Tile, _ label: String, _ byte: UInt8?) {
            tile.label = label
            tile.imageData = byte.map(media)
            tile.imageCredit = byte.map { "credit \($0)" }
            tile.audioData = byte.map { media($0 + 100) }
        }
        func matches(_ label: String, _ byte: UInt8?) -> Bool {
            guard let tile = model.store.liveTile(id) else { return false }
            return tile.label == label && tile.imageData == byte.map(media) && tile.imageCredit == byte.map { "credit \($0)" }
                && tile.audioData == byte.map { media($0 + 100) } && tile.board?.id == model.home.id
        }
        let (old, new): (UInt8?, UInt8?) = (had ? 1 : nil, gets ? 2 : nil)
        set(tile, "old", old)
        try model.context.save()
        model.store.clearUndo()
        model.endEvent()

        // On iOS 27, a first picture leaves the earlier steps to undo (`replacesMedia`).
        let other = try #require(model.home.placedTiles.first { $0.id != id })
        let (otherID, otherLabel) = (other.id, other.label)
        model.store.update(other) { $0.label = "changed" }
        model.endEvent()
        model.store.update(tile) { set($0, "new", new) }
        model.endEvent()
        #expect(matches("new", new))
        for _ in 0..<2 {
            model.store.undo()
            model.endEvent()
            #expect(matches("old", old), "undo")
            model.store.undoManager?.redo()
            model.endEvent()
            #expect(matches("new", new), "redo")
        }
        model.store.undo()
        model.endEvent()
        #expect(matches("old", old))
        if #available(iOS 27, macOS 27, *), !had {
            model.store.undo()
            #expect(model.store.liveTile(otherID)?.label == otherLabel)
        }
    }

    /// A new photo, name and folder in one edit: Undo (the folder, then the tile) takes all of it back,
    /// also after a tile was added in the new folder.
    @Test func undoingAPhotoChangeAlsoUndoesTheNewFolder() throws {
        let model = makeModel()
        let tile = try #require(model.home.placedTiles.first { $0.linkedBoardID == nil })
        let (id, oldLabel) = (tile.id, tile.label)
        tile.imageData = Data(repeating: 1, count: 300_000)
        try model.context.save()
        model.store.clearUndo()
        model.endEvent()
        let boards = Set(model.store.boards().map(\.id))

        model.store.update(tile, newFolderName: "Snacks") {
            $0.label = "snacks"
            $0.imageData = Data(repeating: 2, count: 300_000)
        }
        model.endEvent()
        let folder = try #require(tile.linkedBoardID.flatMap(model.store.board))
        try model.store.addTile(to: folder, row: 0, column: 0, label: "apple", spokenText: "Apple!")
        model.endEvent()

        while model.store.undoManager?.canUndo == true {
            model.store.undo()
            model.endEvent()
        }
        let undone = try #require(model.store.liveTile(id))
        #expect(undone.label == oldLabel && undone.linkedBoardID == nil && undone.imageData?.first == 1)
        #expect(Set(model.store.boards().map(\.id)) == boards)
    }

    @Test func duplicatingABoardCopiesItAndUndoes() throws {
        let model = makeModel()
        let home = model.home
        let before = model.layout(home)
        let boardCount = model.store.boards().count
        model.endEvent()

        let copy = model.store.duplicate(home)
        model.endEvent()

        #expect(copy.name == "\(home.name) copy")
        #expect(!copy.isHome)
        #expect(model.layout(copy) == before, "same spots")
        #expect(Set(copy.placedTiles.map(\.id)).isDisjoint(with: home.placedTiles.map(\.id)), "new IDs")
        #expect(Set(copy.placedTiles.compactMap(\.linkedBoardID)) == Set(home.placedTiles.compactMap(\.linkedBoardID)))
        #expect(model.layout(home) == before)

        model.store.undo()
        #expect(model.store.boards().count == boardCount)
        #expect(model.layout(model.home) == before)
    }

    @Test func choosingAnotherHome() throws {
        let model = makeModel()
        let home = model.home
        let park = model.store.createBoard(name: "Park", rows: 2, columns: 2)
        model.endEvent()

        model.store.setHome(park)
        model.endEvent()
        #expect(model.store.boards().filter(\.isHome).map(\.id) == [park.id])
        model.goHome()
        #expect(model.snapshot?.boardID == park.id)

        model.store.undo()
        #expect(model.store.boards().filter(\.isHome).map(\.id) == [home.id])
    }

    /// Bigger tiles on a board whose last tile is in the last row: keeping the gaps would need more rows
    /// than a board can have, so the tiles close up, in the same order.
    @Test func reflowingClosesUpRatherThanPassTheRowLimit() throws {
        let model = makeModel(starter: false)
        let board = model.store.createBoard(name: "Tall", rows: 20, columns: 8)
        let first = try model.store.addTile(to: board, row: 0, column: 0, label: "first", spokenText: "First!")
        let last = try model.store.addTile(to: board, row: 19, column: 7, label: "last", spokenText: "Last!")

        model.store.setColumns(board, 4)

        #expect(board.columns == 4)
        #expect((first.row, first.column) == (0, 0))
        #expect((last.row, last.column) == (0, 1))
        #expect(board.rows == 1)
        #expect(board.unplacedTiles.isEmpty)
    }

    @Test func theSameTileSizeMovesNothing() throws {
        let model = makeModel()
        let home = model.home
        let before = model.layout(home)
        let (spots, rows) = model.store.reflowedSpots(home, columns: home.columns)
        #expect(spots.count == home.placedTiles.count)
        #expect(home.placedTiles.allSatisfy { spots[$0.id]?.row == $0.row && spots[$0.id]?.column == $0.column })
        #expect(rows == (home.placedTiles.compactMap(\.row).max() ?? -1) + 1)
        model.store.setColumns(home, home.columns)
        #expect(model.layout(home) == before)
    }

    @Test func refusedEditsSayWhy() {
        let two = StoreError.wouldCutOff(["snack", "park"]).errorDescription ?? ""
        #expect(two.contains("“snack”") && two.contains("“park”") && !two.contains("others"))
        let many = StoreError.wouldCutOff(["a", "b", "c", "d"]).errorDescription ?? ""
        #expect(many.contains("others") && !many.contains("“d”"), "three names at most")
        let all = [StoreError.slotTaken, .cannotDeleteHome, .tooSmall].compactMap(\.errorDescription)
        #expect(Set(all).count == 3)
    }

    /// Home can't be deleted while other boards are left (another board must be Home first). The last
    /// board can go: the child then sees "No board yet", and Undo brings it back with its tiles.
    @Test func homeGoesOnlyWhenItsTheLastBoard() throws {
        let model = makeModel()
        let home = model.home
        let before = model.layout(home)
        let park = model.store.createBoard(name: "Park", rows: 2, columns: 2)
        #expect(throws: StoreError.cannotDeleteHome) { try model.store.delete(home) }
        try model.store.delete(park)
        model.endEvent()

        try model.store.delete(home)
        model.endEvent()
        model.goHome()
        #expect(model.snapshot == nil)

        model.store.undo()
        model.goHome()
        #expect(model.snapshot?.isHome == true)
        #expect(model.layout(model.home) == before)
        #expect(throws: StoreError.tooSmall) { try model.store.resize(model.home, rows: 1, columns: 1) }
    }

    /// Renaming or deleting a folder looks up the tiles that open it. Edits that aren't saved yet count: a
    /// link just made is found, one just cleared is not, and a tile being deleted is no trouble.
    @Test(arguments: [false, true])
    func unsavedLinksToAFolderAreSeen(delete: Bool) throws {
        let model = makeModel()
        let folder = model.store.addFolder(named: "Snack", on: model.home, rows: 2, columns: 2)
        let saved = try #require(model.home.placedTiles.first { $0.linkedBoardID == folder.id })
        let others = model.home.placedTiles.filter { $0.id != saved.id }
        let (linked, unlinked, deleted) = (others[0], others[1], others[2])
        for tile in [linked, unlinked, deleted] { tile.label = "snack" }
        unlinked.linkedBoardID = folder.id
        deleted.linkedBoardID = folder.id
        try model.context.save()

        linked.linkedBoardID = folder.id
        unlinked.linkedBoardID = nil
        model.context.delete(deleted)
        let new = Tile(label: "snack", spokenText: "", row: nil, column: nil)
        model.context.insert(new)
        new.board = model.home
        new.linkedBoardID = folder.id

        if delete {
            let folderID = folder.id
            try model.store.delete(folder)
            #expect([saved, linked, new].allSatisfy { $0.linkedBoardID == nil })
            #expect(!model.home.placedTiles.contains { $0.linkedBoardID == folderID })
        } else {
            model.store.rename(folder, to: "Food")
            #expect([saved, linked, new].allSatisfy { $0.label == "Food" })
            #expect(unlinked.label == "snack")
        }
        #expect(model.store.liveTile(deleted.id) == nil)
    }

    /// Two records of one board (sync can make them): the oldest is the one Hum uses, saved or not.
    @Test func theOldestCopyOfABoardIsUsed() throws {
        let model = makeModel()
        let home = model.home
        for seconds in [60.0, -60, 30] {
            let copy = Board(id: home.id, name: "copy \(seconds)", rows: 2, columns: 2)
            copy.createdAt = home.createdAt.addingTimeInterval(seconds)
            model.context.insert(copy)
        }
        #expect(model.store.board(home.id)?.name == "copy -60.0")
        try model.context.save()
        #expect(model.store.board(home.id)?.name == "copy -60.0")
        #expect(model.store.board(UUID()) == nil)
    }

    /// A copied tile, or a tile on a copied board, has everything the original has.
    @Test func copiesKeepEveryDetail() throws {
        let model = makeModel()
        let tile = try #require(model.home.placedTiles.first)
        tile.functionRaw = "protest"
        tile.colorHex = "#123456"
        tile.linkedBoardID = UUID()
        tile.isHidden = true
        tile.symbol = "🍎"
        tile.imageData = Data([1, 2])
        tile.imageCredit = "A credit"
        tile.audioData = Data([3, 4])
        let board = model.store.duplicate(model.home)
        let onBoard = try #require(board.placedTiles.first { $0.row == tile.row && $0.column == tile.column })
        let copy = try #require(model.store.duplicate(tile))
        for copy in [copy, onBoard] {
            #expect(copy.functionRaw == tile.functionRaw && copy.colorHex == tile.colorHex)
            #expect(copy.linkedBoardID == tile.linkedBoardID && copy.isHidden && copy.symbol == tile.symbol)
            #expect(copy.imageData == tile.imageData && copy.imageCredit == tile.imageCredit && copy.audioData == tile.audioData)
        }
    }

    /// SVG pictures are looked for a few tiles at a time. None may be missed, wherever they are.
    @Test(.needsWebKit) func everySVGInABigSetupIsConverted() async throws {
        let model = makeModel()
        let svg = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><circle cx="20" cy="20" r="15" fill="red"/></svg>
            """.utf8)
        let photo = Data([1, 2, 3])
        let tiles = (0..<130).map { Tile(label: "\($0)", spokenText: "", row: nil, column: nil) }
        for (i, tile) in tiles.enumerated() {
            model.context.insert(tile)
            tile.imageData = [0, 60, 129].contains(i) ? svg : photo
        }
        try model.context.save()
        await ImportService.renderImportedSVGs(model)
        #expect(tiles.allSatisfy { $0.imageData.map { !ImageProcessing.isSVG($0) } ?? false })
        #expect(tiles.filter { $0.imageData == photo }.count == 127)
    }

    /// An import that finishes while the check at launch is still running gets its pictures converted too.
    @Test(.needsWebKit) func anSVGThatArrivesDuringTheCheckIsConverted() async throws {
        let model = makeModel()
        let svg = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><circle cx="20" cy="20" r="15" fill="red"/></svg>
            """.utf8)
        // As if the first check had already passed the new tile.
        model.isConvertingSVGs = true
        let tile = try #require(model.home.placedTiles.first)
        tile.imageData = svg
        try model.context.save()
        await ImportService.renderImportedSVGs(model)
        #expect(tile.imageData == svg && model.needsAnotherSVGCheck, "left for the run that is busy")
        model.isConvertingSVGs = false

        let tiles = model.home.placedTiles
        let running = Task { await ImportService.renderImportedSVGs(model) }
        while !model.isConvertingSVGs { await Task.yield() }
        tiles[1].imageData = svg
        try model.context.save()
        await ImportService.renderImportedSVGs(model)
        await running.value
        #expect(tiles.allSatisfy { !($0.imageData.map(ImageProcessing.isSVG) ?? false) })
    }
}
