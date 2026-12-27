// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import HumConfig

@Suite("Merge rules (motor-plan stability)")
struct MergePlannerTests {
    let homeID = UUID()
    let a = UUID(), b = UUID(), c = UUID()

    func existing() -> HumDocument {
        HumDocument(boards: [HumBoard(id: homeID, name: "Home", rows: 2, columns: 2, isHome: true, tiles: [
            HumTile(id: a, label: "stop", spokenText: "Stop!", row: 0, column: 0, function: .protest, image: "media/a.jpg"),
            HumTile(id: b, label: "more", spokenText: "I want more", row: 0, column: 1, function: .request),
        ])])
    }

    @Test func mergeUpdatesMatchingIDsWithoutMovingThem() {
        var incoming = existing()
        incoming.boards[0].tiles[1].spokenText = "Let's do it again!"
        incoming.boards[0].tiles[1].row = 1  // the file asks to move it, but merge never moves
        incoming.boards[0].tiles[0].image = nil  // a file without the photo must not erase it

        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        let tile = plan.result.boards[0].tiles.first { $0.id == b }!
        #expect(tile.spokenText == "Let's do it again!")
        #expect(tile.row == 0 && tile.column == 1)
        #expect(plan.result.boards[0].tiles.first { $0.id == a }?.image == "media/a.jpg")
        #expect(plan.summary.changedTiles == 1)
        #expect(plan.summary.movedTiles == 0)
        #expect(plan.summary.removedTiles == 0)
    }

    @Test func mergeNeverDeletes() {
        var incoming = existing()
        incoming.boards[0].tiles.removeAll()
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        #expect(plan.result.boards[0].tiles.count == 2)
        #expect(plan.summary.sentence == "0 new tiles, 0 changed tiles, 0 removed. No tiles will move.")
    }

    @Test func newTileInFreeSpotIsPlaced() {
        var incoming = existing()
        incoming.boards[0].tiles.append(HumTile(id: c, label: "up", spokenText: "Up!", row: 1, column: 1))
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        #expect(plan.result.boards[0].tile(atRow: 1, column: 1)?.id == c)
        #expect(plan.unplaced.isEmpty)
        #expect(plan.summary.sentence == "1 new tile, 0 changed tiles, 0 removed. No tiles will move.")
    }

    @Test func newTileInTakenSpotBecomesUnplacedAndNothingMoves() {
        var incoming = existing()
        incoming.boards[0].tiles.append(HumTile(id: c, label: "up", spokenText: "Up!", row: 0, column: 0))
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        #expect(plan.result.boards[0].tile(atRow: 0, column: 0)?.id == a)
        #expect(plan.unplaced.map(\.tile.id) == [c])
        #expect(plan.summary.unplacedTiles == 1)
        #expect(plan.summary.sentence.contains("will need a spot"))
    }

    @Test func mergeGrowsGridButNeverShrinks() {
        var incoming = existing()
        incoming.boards[0].rows = 1
        incoming.boards[0].columns = 5
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        #expect(plan.result.boards[0].rows == 2)
        #expect(plan.result.boards[0].columns == 5)
    }

    @Test func mergeKeepsExistingHome() {
        let incoming = HumDocument(boards: [HumBoard(name: "Other", rows: 1, columns: 2, isHome: true)])
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .merge)
        #expect(plan.result.boards.filter(\.isHome).map(\.id) == [homeID])
        #expect(plan.summary.newBoards == 1)
    }

    /// HUM-001: the file's own Home becomes a folder named after the file, opened by a tile on your Home,
    /// so everything that came in can be reached. Nothing already on Home moves.
    @Test func mergedHomeBecomesAFolderOnHome() throws {
        let theirHome = HumBoard(name: "Home", rows: 1, columns: 2, isHome: true, tiles: [
            HumTile(label: "hi", spokenText: "Hi!", row: 0, column: 0),
        ])
        let plan = MergePlanner.plan(existing: existing(), incoming: HumDocument(boards: [theirHome]), mode: .merge, name: "Express2")
        let folder = try #require(plan.result.boards.first { $0.id == theirHome.id })
        #expect(folder.name == "Express2" && !folder.isHome)
        #expect(plan.result.boards.filter { $0.name == "Home" }.count == 1)
        let home = try #require(plan.result.boards.first { $0.id == homeID })
        let opener = try #require(home.tiles.first { $0.linkedBoardID == theirHome.id })
        #expect(opener.label == "Express2" && opener.row == 1 && opener.column == 0)
        #expect(home.tiles.filter { $0.linkedBoardID == nil } == existing().boards[0].tiles)
        #expect(plan.summary.sentence.contains("“Express2”"))
        // Merging the same file again adds no second folder tile.
        let again = MergePlanner.plan(existing: plan.result, incoming: HumDocument(boards: [theirHome]), mode: .merge, name: "Express2")
        #expect(again.summary.newTiles == 0 && again.summary.homeFolderName == nil)
        #expect(again.result == plan.result, "the folder keeps its name, so there's still one board called Home")
        // Also after the parent renamed the folder.
        var renamed = plan.result
        renamed.boards[1].name = "Old boards"
        let third = MergePlanner.plan(existing: renamed, incoming: HumDocument(boards: [theirHome]), mode: .merge)
        #expect(third.result == renamed)
    }

    /// HUM-001: with a full Home, the folder tile waits in the "needs a spot" tray.
    @Test func mergedHomeFolderTileGoesToTheTrayWhenHomeIsFull() {
        var full = existing()
        full.boards[0].tiles.append(HumTile(label: "x", spokenText: "x", row: 1, column: 0))
        full.boards[0].tiles.append(HumTile(label: "y", spokenText: "y", row: 1, column: 1))
        let theirHome = HumBoard(name: "Home", rows: 1, columns: 2, isHome: true)
        let plan = MergePlanner.plan(existing: full, incoming: HumDocument(boards: [theirHome]), mode: .merge, name: "Hum setup 2026-10-12")
        #expect(plan.unplaced.map(\.tile.linkedBoardID) == [theirHome.id])
        #expect(plan.result.boards[0].tiles == full.boards[0].tiles)
    }

    @Test func mergeIsIdempotent() {
        let plan = MergePlanner.plan(existing: existing(), incoming: existing(), mode: .merge)
        #expect(plan.result == existing())
        #expect(plan.summary == MergePlanner.Summary())
    }

    @Test func replaceReportsRemovalsAndMoves() {
        var incoming = existing()
        incoming.boards[0].tiles.removeFirst()          // remove "stop"
        incoming.boards[0].tiles[0].row = 1             // move "more"
        let plan = MergePlanner.plan(existing: existing(), incoming: incoming, mode: .replace)
        #expect(plan.summary.removedTiles == 1)
        #expect(plan.summary.movedTiles == 1)
        #expect(plan.summary.changedTiles == 0)
        #expect(plan.result == incoming)
    }

    /// Everything a file can change on a tile that is already there, and what it can't: its place, its
    /// board, and a picture or recording the file doesn't have.
    @Test func mergeUpdatesWhatATileSaysAndLooksLike() throws {
        var mine = existing()
        mine.boards[0].tiles[0].imageCredit = "Mine"
        mine.boards[0].tiles[0].audio = "media/a.m4a"
        mine.boards[0].tiles[0].extra = ["kept": .bool(true), "note": .string("old")]
        let folder = UUID()
        let theirs = HumTile(id: a, label: "no", spokenText: "No!", row: 1, column: 1, function: .regulation, color: "#112233",
                             linkedBoardID: folder, hidden: true, symbol: "✋", imageCredit: "Theirs", extra: ["note": .string("new")])
        // The file has the tile on another board: it is updated where it is, not added there.
        let incoming = HumDocument(boards: [HumBoard(name: "Other", rows: 2, columns: 2, tiles: [theirs])])

        let plan = MergePlanner.plan(existing: mine, incoming: incoming, mode: .merge)
        #expect(plan.result.boards[0].tiles[0] == HumTile(
            id: a, label: "no", spokenText: "No!", row: 0, column: 0, function: .regulation, color: "#112233",
            linkedBoardID: folder, hidden: true, image: "media/a.jpg", audio: "media/a.m4a", symbol: "✋", imageCredit: "Mine",
            extra: ["kept": .bool(true), "note": .string("new")]))
        #expect(plan.result.boards[1].tiles.isEmpty)
        #expect(plan.changedTileIDs == [a] && plan.newTileIDs.isEmpty)

        // A new picture brings its own credit, even when that is none.
        var pictured = incoming
        pictured.boards[0].tiles[0].image = "media/new.jpg"
        pictured.boards[0].tiles[0].imageCredit = nil
        let tile = MergePlanner.plan(existing: mine, incoming: pictured, mode: .merge).result.boards[0].tiles[0]
        #expect(tile.image == "media/new.jpg" && tile.imageCredit == nil)
    }

    @Test func mergeRenamesABoardAndKeepsItsUnknownFields() {
        var mine = existing()
        mine.boards[0].extra = ["kept": .bool(true), "note": .string("old")]
        var incoming = existing()
        incoming.boards[0].name = "Start"
        incoming.boards[0].isHome = false
        incoming.boards[0].extra = ["note": .string("new")]
        incoming.settings = HumSettings(showLabels: false)
        let result = MergePlanner.plan(existing: mine, incoming: incoming, mode: .merge).result
        #expect(result.boards[0].name == "Start" && result.boards[0].isHome)
        #expect(result.boards[0].extra == ["kept": .bool(true), "note": .string("new")])
        #expect(result.settings == incoming.settings, "used only because the setup had none")
        mine.settings = HumSettings(showLabels: true)
        #expect(MergePlanner.plan(existing: mine, incoming: incoming, mode: .merge).result.settings == mine.settings)
    }

    @Test func replaceTellsNewChangedAndMovedApart() {
        let foodID = UUID()
        var mine = existing()
        mine.boards.append(HumBoard(id: foodID, name: "Food", rows: 2, columns: 2))
        var incoming = mine
        incoming.boards[1].tiles = [incoming.boards[0].tiles.removeLast()]  // the same spot, on another board
        incoming.boards[0].tiles[0].label = "stop it"
        incoming.boards.append(HumBoard(name: "New", rows: 1, columns: 2, tiles: [HumTile(id: c, label: "up", spokenText: "Up!", row: 0, column: 0)]))
        let plan = MergePlanner.plan(existing: mine, incoming: incoming, mode: .replace)
        #expect(plan.summary.newBoards == 1 && plan.summary.movedTiles == 1 && plan.summary.removedTiles == 0)
        #expect(plan.changedTileIDs == [a] && plan.newTileIDs == [c])
    }
}
