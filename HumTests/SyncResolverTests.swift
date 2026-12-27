// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import SwiftData
import HumConfig
@testable import Hum

/// What iCloud can produce when two devices edit offline, and how it's repaired without moving tiles.
@MainActor
@Suite("Sync conflicts")
struct SyncResolverTests {
    @Test func twoTilesInOneSpotTheEarlierOneStays() throws {
        let model = makeModel()
        let before = model.layout(model.home)
        // Device A placed "a" at 3,3 first; device B placed "b" there later. Both arrive.
        let a = Tile(label: "a", spokenText: "All aboard!", row: 3, column: 3)
        a.positionUpdatedAt = .now.addingTimeInterval(-60)
        let b = Tile(label: "b", spokenText: "Choo choo!", row: 3, column: 3)
        model.context.insert(a); a.board = model.home
        model.context.insert(b); b.board = model.home
        let report = SyncResolver.resolve(in: model.context)
        #expect(report.unplacedTiles == 1)
        #expect(a.row == 3 && a.column == 3)
        #expect(b.row == nil)                                  // waits in "needs a spot"
        var after = model.layout(model.home)
        after.removeValue(forKey: "3,3")
        #expect(after == before)                               // nothing else moved
    }

    @Test func duplicateRecordsCollapseToOne() throws {
        let model = makeModel()
        let original = try #require(model.home.placedTiles.first { $0.label == "hi" })
        let copy = Tile(id: original.id, label: "hi", spokenText: "Hi!", row: original.row, column: original.column)
        copy.createdAt = original.createdAt.addingTimeInterval(5)
        model.context.insert(copy); copy.board = model.home
        SyncResolver.resolve(in: model.context)
        let all = try model.context.fetch(FetchDescriptor<Tile>()).filter { $0.id == original.id }
        #expect(all.count == 1)
    }

    /// A device joining sync uploads its untouched starter board, even one made before the family's own
    /// setup. The family's Home stays Home and the starter disappears with its folders (they hold none of
    /// the family's work).
    @Test func familysHomeBeatsAnUntouchedStarterWhichIsRemoved() throws {
        let model = makeModel(newStarter: true)
        let starterIDs = Set(try #require(StarterBoard.document).boards.map(\.id))
        #expect(starterIDs.count == 4)
        #expect(model.store.boards().allSatisfy(StarterBoard.isUntouched))
        let family = Board(name: "Maya's Home", rows: 2, columns: 2, isHome: true)
        family.createdAt = model.home.createdAt.addingTimeInterval(3600)
        model.context.insert(family)
        let report = SyncResolver.resolve(in: model.context)
        #expect(report.removedStarterBoards == 4)
        #expect(model.store.boards().filter(\.isHome).map(\.name) == ["Maya's Home"])
        #expect(!model.store.boards().contains { starterIDs.contains($0.id) })
        #expect(try model.context.fetch(FetchDescriptor<Tile>()).isEmpty)
    }

    /// Hum 1.0's starter (one Home board) is still recognized on a device that made it.
    @Test func anUntouchedStarterFromOneZeroIsRemovedToo() throws {
        let model = makeModel()
        let starterID = model.home.id
        #expect(StarterBoard.homeIDs.contains(starterID) && starterID != StarterBoard.homeID)
        #expect(StarterBoard.isUntouched(model.home))
        let family = Board(name: "Maya's Home", rows: 2, columns: 2, isHome: true)
        family.createdAt = model.home.createdAt.addingTimeInterval(-3600)  // even when it's older
        model.context.insert(family)
        let report = SyncResolver.resolve(in: model.context)
        #expect(report.removedStarterBoards == 1)
        #expect(!model.store.boards().contains { $0.id == starterID })
    }

    /// A folder the family changed stays (it isn't Home any more, but nothing is lost). A changed picture
    /// counts as a change.
    @Test func anEditedStarterFolderIsKept() throws {
        let model = makeModel(newStarter: true)
        let bath = try #require(model.store.boards().first { $0.name == "Bath time" })
        try #require(bath.placedTiles.first).spokenText = "Rubber ducky!"
        let bedtime = try #require(model.store.boards().first { $0.name == "Bedtime" })
        #expect(StarterBoard.isUntouched(bedtime))
        try #require(bedtime.placedTiles.first).imageData = Data([0xFF, 0xD8, 0xFF])
        #expect(!StarterBoard.isUntouched(bedtime))
        let family = Board(name: "Maya's Home", rows: 2, columns: 2, isHome: true)
        family.createdAt = model.home.createdAt.addingTimeInterval(3600)
        model.context.insert(family)
        let report = SyncResolver.resolve(in: model.context)
        #expect(report.removedStarterBoards == 2, "Home and Out the door")
        #expect(Set(model.store.boards().map(\.name)) == ["Maya's Home", "Bath time", "Bedtime"])
    }

    @Test func anEditedStarterLosesHomeButIsKept() throws {
        let model = makeModel()
        let starter = model.home
        try #require(starter.placedTiles.first).spokenText = "Let's go to Grandma's!"
        let family = Board(name: "Maya's Home", rows: 2, columns: 2, isHome: true)
        family.createdAt = starter.createdAt.addingTimeInterval(-3600)  // even when it's older
        model.context.insert(family)
        let report = SyncResolver.resolve(in: model.context)
        #expect(report.removedStarterBoards == 0)
        #expect(!starter.isHome && family.isHome)
        #expect(model.store.boards().contains { $0.id == starter.id })
    }

    /// Two of the family's own Homes (e.g. a "Replace everything" on one device while another was
    /// offline): the newest one, the latest setup, stays Home everywhere.
    @Test func newestOfTwoFamilyHomesWins() {
        let model = makeModel(starter: false)
        let older = Board(name: "Old Home", rows: 2, columns: 2, isHome: true)
        older.createdAt = .now.addingTimeInterval(-3600)
        let newer = Board(name: "New Home", rows: 2, columns: 2, isHome: true)
        model.context.insert(older)
        model.context.insert(newer)
        SyncResolver.resolve(in: model.context)
        #expect(model.store.boards().filter(\.isHome).map(\.name) == ["New Home"])
        #expect(model.store.boards().count == 2)
    }

    /// "Replace everything" on another device can delete the board the child is looking at.
    @Test func aBoardDeletedElsewhereSendsTheChildHome() throws {
        let model = makeModel()
        let folder = model.store.addFolder(named: "Food", on: model.home, rows: 2, columns: 2)
        model.goHome()
        model.open(boardID: folder.id)
        #expect(model.snapshot?.boardID == folder.id)
        model.context.delete(folder)
        try model.context.save()
        model.rebuildSnapshot()  // what a synced change triggers
        #expect(model.snapshot?.boardID == model.home.id)
        #expect(!model.canGoBack)
    }

    /// The older copy of a board stays and takes over the tiles of the other one.
    @Test func duplicateBoardsKeepAllTheirTiles() throws {
        let model = makeModel(starter: false)
        let kept = Board(name: "Food", rows: 2, columns: 2)
        kept.createdAt = .now.addingTimeInterval(-60)
        let copy = Board(id: kept.id, name: "Food", rows: 2, columns: 2)
        model.context.insert(kept)
        model.context.insert(copy)
        let apple = Tile(label: "apple", spokenText: "Apple!", row: 0, column: 0)
        let juice = Tile(label: "juice", spokenText: "Juice please", row: 0, column: 1)
        model.context.insert(apple); apple.board = kept
        model.context.insert(juice); juice.board = copy
        try model.context.save()
        let report = SyncResolver.resolve(in: model.context)
        #expect(report == .init(removedDuplicates: 1))
        #expect(model.store.boards().map(\.persistentModelID) == [kept.persistentModelID])
        #expect(model.layout(kept) == ["0,0": "apple", "0,1": "juice"])
    }

    /// A tile below the last row adds the row it needs. A tile outside the grid any other way waits in the
    /// tray, and a tile without a board is left alone.
    @Test func tilesOutsideTheGridGrowTheBoardOrWait() throws {
        let model = makeModel(starter: false)
        let board = Board(name: "Home", rows: 2, columns: 2, isHome: true)
        model.context.insert(board)
        func add(_ label: String, _ row: Int?, _ column: Int?, on board: Board?) -> Tile {
            let tile = Tile(label: label, spokenText: label, row: row, column: column)
            model.context.insert(tile)
            tile.board = board
            return tile
        }
        let below = add("below", 3, 1, on: board)
        let right = add("right", 0, 2, on: board)
        let negative = add("negative", -1, 0, on: board)
        let waiting = add("waiting", nil, nil, on: board)
        let lost = add("lost", 9, 9, on: nil)
        try model.context.save()
        let report = SyncResolver.resolve(in: model.context)
        #expect(report == .init(unplacedTiles: 2))
        #expect(board.rows == 4 && board.columns == 2)
        #expect(below.row == 3 && below.column == 1)
        for tile in [right, negative, waiting] { #expect(tile.row == nil && tile.column == nil) }
        #expect(lost.row == 9 && lost.column == 9 && lost.board == nil)
    }

    /// Edits that aren't saved yet count: a tile being deleted doesn't hold a spot, a new one does.
    @Test func unsavedChangesAreSeen() throws {
        let model = makeModel(starter: false)
        let board = Board(name: "Home", rows: 2, columns: 2, isHome: true)
        model.context.insert(board)
        let tiles = (0..<4).map { i in
            let tile = Tile(label: "\(i)", spokenText: "\(i)", row: 0, column: i < 2 ? 0 : 1)
            tile.positionUpdatedAt = .now.addingTimeInterval(Double(i))
            return tile
        }
        for tile in tiles.prefix(3) { model.context.insert(tile); tile.board = board }
        try model.context.save()
        model.context.delete(tiles[0])                          // was in 0,0 with tile 1
        model.context.insert(tiles[3]); tiles[3].board = board  // joins tile 2 in 0,1
        let report = SyncResolver.resolve(in: model.context)
        #expect(report == .init(unplacedTiles: 1))
        #expect(model.layout(board) == ["0,0": "1", "0,1": "2"])
        #expect(tiles[3].row == nil)
    }

    /// After a launch nothing is loaded yet. The repair must find the same problems, and a second one none.
    @Test func repairsAStoreThatIsNotLoadedYet() throws {
        let model = makeModel()
        let home = model.home
        for (i, seconds) in [-20.0, -30, -10].enumerated() {
            let tile = Tile(label: "new \(i)", spokenText: "New \(i)", row: 3, column: 3)
            tile.positionUpdatedAt = .now.addingTimeInterval(seconds)
            model.context.insert(tile)
            tile.board = home
        }
        try model.context.save()
        let fresh = ModelContext(model.container)
        #expect(SyncResolver.resolve(in: fresh) == .init(unplacedTiles: 2))
        #expect(SyncResolver.resolve(in: fresh).isEmpty)
        let placed = try fresh.fetch(FetchDescriptor<Tile>()).filter { $0.label.hasPrefix("new ") && $0.row != nil }
        #expect(placed.map(\.label) == ["new 1"])
    }

    @Test func cleanStoreIsLeftAlone() {
        let model = makeModel()
        #expect(SyncResolver.resolve(in: model.context).isEmpty)
    }
}
