// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import HumConfig
@testable import Hum

/// Photo scenes in the app's store: importing, exporting, copying, undo, and never as Home.
@MainActor
@Suite("Photo scenes in the store")
struct SceneStoreTests {
    static let slideArea = HumArea(shape: .oval, x: 0.1, y: 0.2, width: 0.3, height: 0.25)

    /// 2400 × 1200, so both picture sizes have something to shrink.
    static func bigPicture() throws -> Data { try #require(ImportMediaTests.bigTransparentPNG()) }

    /// A folder on Home that is a scene with one area.
    func addScene(_ model: AppModel) throws -> (board: Board, tile: Tile) {
        let board = model.store.addFolder(named: "Park", on: model.home, rows: 2, columns: 2)
        let photo = try #require(ImageProcessing.scenePhotoData(from: try Self.bigPicture()))
        let tile = model.store.addTile(to: board, row: 0, column: 0) {
            $0.label = "slide"
            $0.spokenText = "Let's go down the slide!"
            $0.area = Self.slideArea
        }
        model.store.withoutUndo {
            board.photoData = photo
            board.hideOutlines = true
        }
        model.store.clearUndo()
        return (board, tile)
    }

    func package(_ model: AppModel) throws -> Data {
        let (document, media) = ConfigBridge.export(boards: model.store.boards())
        return try HumPackage.write(document, media: media)
    }

    func importFile(_ data: Data, into model: AppModel, mode: MergePlanner.Mode, background: Bool = true) async throws {
        let service = ImportService(model: model)
        let pending = try await service.prepare(data: data, fileName: "park.hum")
        if background {
            try await service.apply(pending, mode: mode) { _ in }
        } else {
            try service.apply(pending, mode: mode)
        }
    }

    @Test func aScenePhotoIsBiggerThanATilePicture() throws {
        let photo = try #require(ImageProcessing.scenePhotoData(from: try Self.bigPicture()))
        #expect(try ImportMediaTests.pixelSize(photo) == (2048, 1024))
        #expect(try #require(ConfigBridge.preparedPhoto(photo)) == photo, "Hum's own photo is kept byte for byte")
        #expect(ConfigBridge.preparedPhoto(Data("not a picture".utf8)) == nil)
    }

    @Test(arguments: [MergePlanner.Mode.merge, .replace], [true, false])
    func exportThenImportKeepsTheScene(mode: MergePlanner.Mode, background: Bool) async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        #expect(model.store.hasScenes)

        let other = makeModel(starter: false)
        #expect(!other.store.hasScenes)
        try await importFile(try package(model), into: other, mode: mode, background: background)
        let imported = try #require(other.store.board(board.id))
        #expect(imported.isScene && imported.hideOutlines && imported.photoData == board.photoData)
        #expect(imported.extraJSON == nil)
        let area = try #require(other.store.liveTile(tile.id))
        #expect(area.area == Self.slideArea && area.row == 0 && area.column == 0)
        #expect(area.extraJSON == nil)
    }

    /// The same file as a scene's photo and as a tile's picture: each gets its own size.
    @Test func aFileUsedTwiceIsPreparedForBoth() async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        var document = ConfigBridge.export(boards: model.store.boards()).document
        let index = try #require(document.boards.firstIndex { $0.id == board.id })
        document.boards[index].photo = "media/same.png"
        document.boards[index].tiles[0].image = "media/same.png"
        let file = try HumPackage.write(document, media: ["media/same.png": try Self.bigPicture()])
        let other = makeModel(starter: false)
        try await importFile(file, into: other, mode: .replace)
        #expect(try ImportMediaTests.pixelSize(#require(other.store.board(board.id)?.photoData)).0 == 2048)
        #expect(try ImportMediaTests.pixelSize(#require(other.store.liveTile(tile.id)?.imageData)).0 == 1024)
    }

    /// The file's photo has the same name as the one here. A merge must still keep the one here.
    @Test func aMergeKeepsThePhotoAndTheAreas() async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        let photo = board.photoData
        var (document, media) = ConfigBridge.export(boards: model.store.boards())
        let index = try #require(document.boards.firstIndex { $0.id == board.id })
        media[try #require(document.boards[index].photo)] = try Self.bigPicture()
        document.boards[index].tiles[0].area?.x = 0.6
        document.boards[index].tiles[0].spokenText = "Wheee!"
        try await importFile(try HumPackage.write(document, media: media), into: model, mode: .merge)
        #expect(board.photoData == photo)
        #expect(tile.area == Self.slideArea && tile.spokenText == "Wheee!")
    }

    /// What an older Hum leaves after importing a scene: a grid, with the new fields kept as unknown ones.
    @Test func aSceneThatWentThroughAnOlderHumComesBack() async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        let file = try package(model)
        let area = try JSONValue.parse(try #require(tile.areaJSON))
        model.store.withoutUndo {
            board.photoData = nil
            board.hideOutlines = false
            board.extraJSON = ConfigBridge.encodeExtra(["photo": .string("media/x.jpg"), "hideOutlines": .bool(true)])
            tile.area = nil
            tile.extraJSON = ConfigBridge.encodeExtra(["area": area])
        }
        let exported = try #require(ConfigBridge.export(boards: [board]).document.boards.first)
        #expect(exported.photo == nil && exported.extra.isEmpty, "a file never names a photo it doesn't have")
        #expect(exported.tiles[0].area == Self.slideArea && exported.tiles[0].extra.isEmpty)

        try await importFile(file, into: model, mode: .merge)
        #expect(board.isScene && board.hideOutlines && tile.area == Self.slideArea)
        #expect(board.extraJSON == nil && tile.extraJSON == nil)
    }

    @Test func undoOfAMergeTakesTheNewPhotoAwayAgain() async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        let file = try package(model)
        model.store.withoutUndo {
            board.photoData = nil
            tile.area = nil
        }
        try await importFile(file, into: model, mode: .merge)
        #expect(board.isScene)
        model.endEvent()
        model.store.undo()
        #expect(model.store.board(board.id)?.photoData == nil && model.store.liveTile(tile.id)?.area == nil)
        #expect(model.store.liveTile(tile.id)?.board?.id == board.id)
        model.store.undoManager?.redo()
        #expect(model.store.board(board.id)?.isScene == true && model.store.liveTile(tile.id)?.area == Self.slideArea)
    }

    @Test func undoOfReplaceBringsTheSceneBack() async throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        let (boardID, tileID, photo) = (board.id, tile.id, board.photoData)
        try await importFile(try package(makeModel()), into: model, mode: .replace)
        #expect(model.store.board(boardID) == nil)
        model.endEvent()
        model.store.undo()
        let back = try #require(model.store.board(boardID))
        #expect(back.photoData == photo && back.hideOutlines && model.store.liveTile(tileID)?.area == Self.slideArea)
    }

    @Test func deletingASceneCanBeUndone() throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        let (boardID, tileID, photo) = (board.id, tile.id, board.photoData)
        try model.store.delete(board)
        #expect(!model.store.hasScenes)
        model.endEvent()
        model.store.undo()
        let back = try #require(model.store.board(boardID))
        #expect(back.photoData == photo && back.hideOutlines && model.store.liveTile(tileID)?.area == Self.slideArea)
    }

    @Test func deletingAnAreaCanBeUndone() throws {
        let model = makeModel()
        let (_, tile) = try addScene(model)
        let id = tile.id
        model.store.delete(tile)
        model.endEvent()
        model.store.undo()
        #expect(model.store.liveTile(id)?.area == Self.slideArea)
    }

    @Test func aCopiedSceneHasThePhotoAndTheAreas() throws {
        let model = makeModel()
        let (board, _) = try addScene(model)
        let copy = model.store.duplicate(board)
        #expect(copy.photoData == board.photoData && copy.hideOutlines)
        #expect(copy.placedTiles.map(\.area) == [Self.slideArea])
    }

    /// An area is a place in one photo. On another board it would be a random spot.
    @Test func aTileThatLeavesTheSceneLosesItsArea() throws {
        let model = makeModel()
        let (board, tile) = try addScene(model)
        model.store.moveToBoard(tile, model.home)
        #expect(tile.area == nil)
        model.endEvent()
        model.store.undo()
        #expect(tile.area == Self.slideArea && tile.board?.id == board.id)
        model.store.move(tile, to: 1, column: 1, on: board)
        #expect(tile.area == Self.slideArea, "moving it in the grid doesn't change the photo")
    }

    @Test func aSceneIsNeverHome() throws {
        let model = makeModel()
        let (board, _) = try addScene(model)
        let home = model.home
        model.store.setHome(board)
        #expect(home.isHome && !board.isHome)
        // An older Hum on another device can do it. Then it is a grid, and the photo is kept.
        model.store.withoutUndo {
            home.isHome = false
            board.isHome = true
        }
        #expect(!board.isScene && !model.store.hasScenes)
        let exported = ConfigBridge.export(boards: [board])
        #expect(exported.document.boards[0].photo != nil && exported.media.count == 1)
    }
}
