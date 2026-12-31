// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import Foundation
import Testing
import HumConfig
@testable import Hum

/// Drawing, moving and resizing parts of a photo.
@Suite("Scene editing geometry")
struct SceneEditingTests {
    let photo = CGRect(x: 10, y: 20, width: 400, height: 300)
    let part = CGRect(x: 100, y: 100, width: 80, height: 60)

    @Test func aDragDrawsMovesOrResizes() {
        #expect(SceneEditing.action(at: CGPoint(x: 140, y: 130), selected: nil) == .draw)
        #expect(SceneEditing.action(at: CGPoint(x: 140, y: 130), selected: part) == .move)
        #expect(SceneEditing.action(at: CGPoint(x: 300, y: 250), selected: part) == .draw)
        #expect(SceneEditing.action(at: CGPoint(x: 95, y: 95), selected: part) == .resize(.topLeft))
        #expect(SceneEditing.action(at: CGPoint(x: 188, y: 168), selected: part) == .resize(.bottomRight))
        let small = CGRect(x: 100, y: 100, width: 44, height: 44)
        #expect(SceneEditing.action(at: CGPoint(x: 122, y: 122), selected: small) == .move, "A small part still moves")
    }

    @Test func drawingWorksInEveryDirectionAndStaysOnThePhoto() {
        let expected = CGRect(x: 50, y: 60, width: 100, height: 90)
        #expect(SceneEditing.drawn(from: CGPoint(x: 50, y: 60), to: CGPoint(x: 150, y: 150), in: photo) == expected)
        #expect(SceneEditing.drawn(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 50, y: 60), in: photo) == expected)
        #expect(SceneEditing.drawn(from: CGPoint(x: 350, y: 250), to: CGPoint(x: 900, y: 900), in: photo)
                == CGRect(x: 350, y: 250, width: 60, height: 70))
        #expect(SceneEditing.drawn(from: CGPoint(x: 50, y: 60), to: CGPoint(x: 150, y: 62), in: photo) == nil, "Too thin")
        #expect(SceneEditing.drawn(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 5, y: 200), in: photo) == nil, "Beside the photo")
    }

    @Test func movingStopsAtTheEdge() {
        #expect(SceneEditing.moved(part, by: CGSize(width: 10, height: -5), in: photo).origin == CGPoint(x: 110, y: 95))
        let far = SceneEditing.moved(part, by: CGSize(width: 999, height: -999), in: photo)
        #expect(far == CGRect(x: 330, y: 20, width: 80, height: 60))
    }

    @Test(arguments: SceneEditing.Corner.allCases)
    func resizingKeepsTheOtherCorner(corner: SceneEditing.Corner) {
        let left = corner == .topLeft || corner == .bottomLeft, top = corner == .topLeft || corner == .topRight
        for offset in [CGSize(width: 999, height: 999), CGSize(width: -999, height: -999), CGSize(width: 7, height: -7)] {
            let rect = SceneEditing.resized(part, corner, by: offset, in: photo)
            #expect((left ? rect.maxX : rect.minX) == (left ? part.maxX : part.minX))
            #expect((top ? rect.maxY : rect.minY) == (top ? part.maxY : part.minY))
            #expect(rect.width >= SceneEditing.minimumSide && rect.height >= SceneEditing.minimumSide)
            #expect(photo.contains(rect))
        }
    }

    @Test func fractionsGoThereAndBack() {
        let area = SceneEditing.area(part, in: photo, shape: .oval, extra: ["note": .string("kept")])
        #expect(area.shape == .oval && area.isInsidePhoto && area.extra["note"] == .string("kept"))
        let back = SceneMetrics.rect(of: area, in: photo)
        #expect(abs(back.minX - part.minX) < 0.1 && abs(back.maxY - part.maxY) < 0.1)
        #expect(SceneEditing.area(photo, in: photo, shape: .box).isInsidePhoto)
        #expect(SceneEditing.area(CGRect(x: 409, y: 319, width: 1, height: 1), in: photo, shape: .box).isInsidePhoto)
        #expect(SceneEditing.area(part, in: .zero, shape: .box) == SceneEditing.middle(.box))
    }

    @Test func stepsAndCopiesStayOnThePhoto() {
        let areas = [HumArea(x: 0, y: 0, width: 0.01, height: 0.02), HumArea(x: 0.7, y: 0.7, width: 0.3, height: 0.3),
                     HumArea(x: 0, y: 0, width: 1, height: 1), SceneEditing.middle(.oval)]
        for start in areas {
            #expect(SceneEditing.nudged(start).isInsidePhoto)
            for step in SceneEditing.Step.allCases {
                var area = start
                for _ in 0..<30 { area = SceneEditing.stepped(area, step) }
                #expect(area.isInsidePhoto, "\(step) from \(start)")
            }
        }
        let bigger = SceneEditing.stepped(SceneEditing.middle(.box), .bigger)
        #expect(bigger.width > 0.3 && bigger.x < 0.35, "It grows from its middle")
        #expect(SceneEditing.nudged(areas[1]).x < 0.7, "At the edge the copy goes the other way")
    }

    @Test func aTapSelectsTheSmallestPart() {
        let parts = [(id: "tree", area: HumArea(x: 0, y: 0, width: 0.8, height: 0.8)),
                     (id: "bird", area: HumArea(shape: .oval, x: 0.2, y: 0.2, width: 0.2, height: 0.2))]
        #expect(SceneEditing.part(at: CGPoint(x: 130, y: 110), in: photo, of: parts) == "bird")
        #expect(SceneEditing.part(at: CGPoint(x: 92, y: 82), in: photo, of: parts) == "tree", "The oval's empty corner")
        #expect(SceneEditing.part(at: CGPoint(x: 400, y: 310), in: photo, of: parts) == nil)
    }

    @Test func aPartUnder44PointsIsHardToTap() {
        let size = CGSize(width: 2048, height: 1024)
        let area = HumArea(x: 0, y: 0, width: 0.1, height: 0.2)
        #expect(SceneEditing.isHardToTap(area, photo: size, in: CGSize(width: 390, height: 700)), "39 points on an iPhone")
        #expect(!SceneEditing.isHardToTap(area, photo: size, in: CGSize(width: 1000, height: 700)))
        #expect(!SceneEditing.isHardToTap(area, photo: size, in: .zero), "Not known yet")
    }
}

/// What the scene editor saves. Each change is one undo step.
@MainActor
@Suite("Scene editor changes")
struct SceneEditorStoreTests {
    static let area = HumArea(x: 0.1, y: 0.1, width: 0.2, height: 0.2)

    static func photo() throws -> Data { try #require(ImageProcessing.scenePhotoData(from: SceneStoreTests.bigPicture())) }

    func makeScene(_ model: AppModel, columns: Int = 2) throws -> Board {
        let scene = model.store.addScene(named: "Park", photo: try Self.photo(), on: model.home, columns: columns)
        model.endEvent()
        return scene
    }

    func addPart(_ model: AppModel, _ scene: Board, _ label: String = "slide") throws -> Tile {
        let spot = try #require(model.store.nextSpot(on: scene))
        let tile = model.store.addTile(to: scene, row: spot.row, column: spot.column) {
            $0.label = label
            $0.spokenText = label
            $0.area = Self.area
        }
        model.endEvent()
        return tile
    }

    @Test func aNewSceneHasAFolderTileAndUndoRemovesBoth() throws {
        let model = makeModel()
        let (boards, tiles) = (model.store.boards().count, model.home.placedTiles.count)
        let id = try makeScene(model).id
        let scene = try #require(model.store.board(id))
        #expect(scene.isScene && !scene.hideOutlines && scene.name == "Park")
        let folder = try #require(model.home.placedTiles.first { $0.linkedBoardID == id })
        #expect(folder.label == "Park" && folder.imageData != nil && folder.area == nil)
        model.store.undo()
        #expect(model.store.board(id) == nil && model.store.boards().count == boards)
        #expect(model.home.placedTiles.count == tiles)

        model.store.undoManager?.redo()
        let again = try #require(model.store.board(id), "Redo makes it again")
        #expect(again.isScene, "with its photo")
        #expect(model.home.placedTiles.contains { $0.linkedBoardID == id })
    }

    @Test func aSceneGrowsUntilTheFormatIsFull() throws {
        let model = makeModel()
        let scene = try makeScene(model, columns: 1)
        for i in 0..<20 { _ = try addPart(model, scene, "part \(i)") }
        #expect(scene.rows == 20 && scene.placedTiles.count == 20)
        #expect(model.store.nextSpot(on: scene) == nil)
        let tile = try #require(scene.placedTiles.first)
        let copy = try #require(model.store.duplicate(tile))
        #expect(copy.row == nil)
        #expect(!model.store.setArea(Self.area, of: copy), "No spot left")
    }

    @Test func eachAreaChangeIsOneUndoStepAndKeepsTheTile() throws {
        let model = makeModel()
        let scene = try makeScene(model)
        let id = try addPart(model, scene).id
        var moved = Self.area
        moved.x = 0.5
        model.store.setArea(moved, of: try #require(model.store.liveTile(id)))
        model.endEvent()
        var oval = moved
        oval.shape = .oval
        model.store.setArea(oval, of: try #require(model.store.liveTile(id)))
        model.endEvent()
        model.store.undo()
        #expect(model.store.liveTile(id)?.area == moved)
        model.store.undo()
        let tile = try #require(model.store.liveTile(id))
        #expect(tile.area == Self.area && tile.board?.id == scene.id && tile.row == 0 && tile.column == 0)
        model.store.undo()
        #expect(model.store.liveTile(id) == nil && model.store.board(scene.id)?.isScene == true)
    }

    @Test func aTileFromTheTrayGetsASpotAndAnArea() throws {
        let model = makeModel()
        let scene = try makeScene(model)
        for label in ["slide", "swing"] { _ = try addPart(model, scene, label) }
        let hi = try #require(model.home.placedTiles.first { $0.linkedBoardID == nil })
        #expect(!model.store.moveToBoard(hi, scene), "The scene's one row is full")
        model.endEvent()
        #expect(hi.row == nil && hi.area == nil)
        #expect(model.store.setArea(Self.area, of: hi))
        model.endEvent()
        #expect(hi.row == 1 && hi.column == 0 && scene.rows == 2 && hi.area == Self.area)
        model.store.undo()
        #expect(hi.row == nil && hi.area == nil && scene.rows == 1 && hi.board?.id == scene.id)
    }

    @Test func aCopyIsNextToTheOriginal() throws {
        let model = makeModel()
        let scene = try makeScene(model)
        let tile = try addPart(model, scene)
        let copy = try #require(model.store.duplicate(tile))
        #expect(copy.area == SceneEditing.nudged(Self.area) && copy.area != tile.area && copy.row != nil)
    }

    @Test func undoBringsBackTheOldPhoto() throws {
        let model = makeModel()
        let id = try makeScene(model).id
        let old = try Self.photo()
        let new = try #require(SmallPhoto.square)
        model.store.setScenePhoto(new, of: try #require(model.store.board(id)))
        model.endEvent()
        #expect(model.store.board(id)?.photoData == new)
        model.store.undo()
        #expect(model.store.board(id)?.photoData == old)
        model.store.undoManager?.redo()
        #expect(model.store.board(id)?.photoData == new)
    }

    @Test func outlinesHideAndComeBack() throws {
        let model = makeModel()
        let scene = try makeScene(model)
        model.store.setHideOutlines(true, of: scene)
        model.endEvent()
        #expect(scene.hideOutlines)
        model.store.undo()
        #expect(!scene.hideOutlines)
    }
}

enum SmallPhoto {
    /// A small gray picture, different from `SceneStoreTests.bigPicture`.
    static var square: Data? {
        let context = CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        return context?.makeImage().flatMap { ImageProcessing.jpegData($0) }
    }
}
