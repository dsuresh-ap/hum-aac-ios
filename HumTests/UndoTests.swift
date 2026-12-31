// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import HumConfig
import SwiftData
import Testing
@testable import Hum

/// HUM-057: Undo and Redo of every edit put every tile and board back exactly, on every iOS version.
@MainActor
@Suite("Undo")
struct UndoTests {
    enum Edit: String, CaseIterable {
        case editWords, editPicture, addFirstPicture, renameFolderTile, editWithNewFolder
        case addTile, addTileInSpareRow, addTileWithFolder, addFolder, makeFolder
        case move, moveToSpareRow, swap, moveToFolder, duplicateTile, hide
        case tileSize, gridSize, renameBoard, setHome, newBoard, duplicateBoard, carBoards
        case addScene, moveArea, putInPhoto, hideOutlines, scenePhoto
        case deleteTile, deleteBoard
    }

    @Test(arguments: Edit.allCases)
    func undoAndRedoPutEverythingBack(edit: Edit) throws {
        // SwiftData's own undo went wrong only some of the time, so once isn't enough.
        for _ in 0..<5 {
            let model = try prepared()
            let before = try everything(model)
            try run(edit, model)
            model.endEvent()
            let after = try everything(model)
            #expect(after != before, "\(edit) changed nothing")
            for _ in 0..<2 {
                model.store.undo()
                model.endEvent()
                #expect(try everything(model) == before, "Undo of \(edit)")
                model.store.undoManager?.redo()
                model.endEvent()
                #expect(try everything(model) == after, "Redo of \(edit)")
            }
        }
    }

    /// Edits in a row: each Undo goes back one, to the start, and Redo goes all the way forward again.
    @Test func manyStepsBackAndForward() throws {
        let model = try prepared()
        let edits: [Edit] = [.addTile, .editWords, .moveToSpareRow, .editPicture, .addFolder, .swap, .duplicateTile, .moveToFolder,
                             .editWords, .renameBoard, .tileSize, .hide, .duplicateBoard, .addScene, .moveArea, .putInPhoto]
        var states = [try everything(model)]
        for edit in edits {
            try run(edit, model)
            model.endEvent()
            states.append(try everything(model))
        }
        for i in edits.indices.reversed() {
            model.store.undo()
            model.endEvent()
            #expect(try everything(model) == states[i], "Undo of step \(i), \(edits[i])")
        }
        #expect(model.store.undoManager?.canUndo == false)
        for i in edits.indices {
            model.store.undoManager?.redo()
            model.endEvent()
            #expect(try everything(model) == states[i + 1], "Redo of step \(i), \(edits[i])")
        }
    }

    // MARK: Setup

    /// The starter, plus a folder with a tile, and a scene with a tile in its photo and one that isn't.
    private func prepared() throws -> AppModel {
        // 150 models, all kept until the run ends. Speech for all of them would hold up a slow CI Mac for minutes.
        let model = makeModel(speech: ProcessInfo.processInfo.environment["HUM_AB_OLD"] == "1")
        let store = model.store
        let up = try tile("up", model)
        up.imageData = Data(repeating: 1, count: 300_000)
        let folder = store.addFolder(named: "Box", on: model.home, rows: 2, columns: 2)
        try store.addTile(to: folder, row: 0, column: 0, label: "ball", spokenText: "Ball!")
        let scene = Board(name: "Park", rows: 1, columns: 1)
        model.context.insert(scene)
        scene.photoData = Data(repeating: 3, count: 300_000)
        for (label, column) in [("pond", 0), ("duck", nil)] as [(String, Int?)] {
            let tile = Tile(label: label, spokenText: label, row: column.map { _ in 0 }, column: column)
            model.context.insert(tile)
            tile.board = scene
            if column != nil { tile.area = HumArea(shape: .box, x: 0.1, y: 0.1, width: 0.3, height: 0.3) }
        }
        try model.context.save()
        model.endEvent()
        store.clearUndo()
        return model
    }

    private func tile(_ label: String, _ model: AppModel) throws -> Tile {
        try #require(try model.context.fetch(FetchDescriptor<Tile>()).first { $0.label == label }, "no tile \(label)")
    }

    private func board(_ name: String, _ model: AppModel) throws -> Board {
        try #require(model.store.boards().first { $0.name == name }, "no board \(name)")
    }

    private func run(_ edit: Edit, _ model: AppModel) throws {
        let store = model.store
        let home = model.home
        switch edit {
        case .editWords: store.update(try tile("hi", model)) { $0.spokenText += " again" }
        case .editPicture: store.update(try tile("up", model)) { $0.imageData = Data(repeating: 2, count: 300_000) }
        case .addFirstPicture: store.update(try tile("hi", model)) { $0.imageData = Data(repeating: 2, count: 300_000) }
        case .renameFolderTile: store.update(try tile("Box", model)) { $0.label = "Toys" }
        case .editWithNewFolder: store.update(try tile("hi", model), newFolderName: "Greetings") { $0.spokenText = "Hello!" }
        case .addTile:
            let spot = try #require(store.firstEmptySpot(on: home))
            try store.addTile(to: home, row: spot.row, column: spot.column, label: "new", spokenText: "New!")
        case .addTileInSpareRow: try store.addTile(to: home, row: home.rows, column: 0, label: "new", spokenText: "New!")
        case .addTileWithFolder:
            store.addTile(to: home, row: home.rows, column: 0, newFolderName: "Pets") {
                $0.label = "pets"
                $0.imageData = Data(repeating: 4, count: 300_000)
            }
        case .addFolder: store.addFolder(named: "Places", on: home, rows: 2, columns: 2)
        case .makeFolder: store.makeFolder(named: "Games", for: try tile("play", model), rows: 2, columns: 2)
        case .move:
            let spot = try #require(store.firstEmptySpot(on: home))
            store.move(try tile("hi", model), to: spot.row, column: spot.column, on: home)
        case .moveToSpareRow: store.move(try tile("funny", model), to: home.rows, column: 0, on: home)
        case .swap:
            let other = try tile("stop", model)
            store.move(try tile("help", model), to: try #require(other.row), column: try #require(other.column), on: home)
        case .moveToFolder: store.moveToBoard(try tile("more", model), try board("Box", model))
        case .duplicateTile: store.duplicate(try tile("up", model))
        case .hide: store.setHidden(try tile("up", model), true)
        case .tileSize: store.setColumns(home, home.columns + 1)
        case .gridSize: try store.resize(home, rows: home.rows + 1, columns: home.columns + 1)
        case .renameBoard: store.rename(try board("Box", model), to: "Toy box")
        case .setHome: store.setHome(try board("Box", model))
        case .newBoard: store.createBoard(name: "Spare", rows: 2, columns: 2)
        case .duplicateBoard: store.duplicate(home)
        case .carBoards: CarBoard.makeStarterBoards(in: model)
        case .addScene: store.addScene(named: "Beach", photo: Data(repeating: 5, count: 300_000), on: home, columns: 2)
        case .moveArea: store.setArea(HumArea(shape: .oval, x: 0.5, y: 0.5, width: 0.2, height: 0.2), of: try tile("pond", model))
        case .putInPhoto: store.setArea(HumArea(shape: .box, x: 0.6, y: 0.1, width: 0.2, height: 0.2), of: try tile("duck", model))
        case .hideOutlines: store.setHideOutlines(true, of: try board("Park", model))
        case .scenePhoto: store.setScenePhoto(Data(repeating: 6, count: 300_000), of: try board("Park", model))
        case .deleteTile: store.delete(try tile("up", model))
        case .deleteBoard: try store.delete(try board("Box", model))
        }
    }

    /// Every tile and board, with all a parent or child can see, as lines of text. Read from the store in a
    /// context of its own: reading them in the app's loads each tile's board, and that hid the bug.
    private func everything(_ model: AppModel) throws -> [String] {
        try model.context.save()
        let context = ModelContext(model.context.container)
        func media(_ data: Data?) -> String { data.map { "\($0.count)/\($0.first ?? 0)" } ?? "-" }
        func name(_ id: UUID?) -> String { id?.uuidString ?? "-" }
        let tiles = try context.fetch(FetchDescriptor<Tile>()).map { tile in
            let spot = "\(tile.row ?? -1),\(tile.column ?? -1)"
            let area = tile.areaJSON.map { String(decoding: $0, as: UTF8.self) } ?? "-"
            return "tile \(name(tile.id)) on \(name(tile.board?.id)) at \(spot): \(tile.label)|\(tile.spokenText)|\(tile.symbol ?? "-")|"
                + "\(tile.functionRaw ?? "-")|\(tile.isHidden)|\(name(tile.linkedBoardID))|\(media(tile.imageData))|\(media(tile.audioData))|\(area)"
        }
        let boards = try context.fetch(FetchDescriptor<Board>()).map { board in
            "board \(name(board.id)): \(board.name)|\(board.rows)x\(board.columns)|\(board.isHome)|\(media(board.photoData))|"
                + "\(board.hideOutlines)|\((board.tiles ?? []).count) tiles"
        }
        return (tiles + boards).sorted()
    }
}
