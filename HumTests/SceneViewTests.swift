// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import Foundation
import HumConfig
import Testing
@testable import Hum

/// What the child sees of a photo scene: the photo and its areas, or a grid when there's nothing to tap.
@MainActor
@Suite("Photo scenes for the child")
struct SceneViewTests {
    private func makeScene(_ model: AppModel) throws -> (board: Board, tile: Tile) {
        try SceneStoreTests().addScene(model)
    }

    @Test func theChildSeesThePhotoAndItsAreas() throws {
        let model = makeModel()
        let (board, tile) = try makeScene(model)
        model.open(boardID: board.id)
        let snapshot = try #require(model.snapshot)
        let scene = try #require(snapshot.scene)
        #expect(!scene.showsOutlines, "The test scene hides them")
        #expect(max(scene.photo.width, scene.photo.height) == ImageProcessing.maxScenePixelSize, "Big enough for the screen")
        #expect(snapshot.cells[0][0]?.id == tile.id)
        #expect(snapshot.cells[0][0]?.area == SceneStoreTests.slideArea)
    }

    /// Going back to a scene must not decode its photo again.
    @Test func thePhotoIsKeptBetweenBoards() throws {
        let model = makeModel()
        let (board, _) = try makeScene(model)
        model.open(boardID: board.id)
        let first = try #require(model.snapshot?.scene?.photo)
        model.goHome()
        #expect(model.snapshot?.scene == nil)
        model.open(boardID: board.id)
        #expect(model.snapshot?.scene?.photo === first)
    }

    /// A tile with no area isn't in the photo, so the child can't tap it and the word finder can't lead to it.
    @Test func aTileWithoutAnAreaIsNotInTheScene() throws {
        let model = makeModel()
        let (board, slide) = try makeScene(model)
        let swing = model.store.addTile(to: board, row: 0, column: 1) { $0.label = "zigzag"; $0.spokenText = "Zigzag!" }
        model.open(boardID: board.id)
        #expect(model.snapshot?.cells.joined().compactMap { $0?.id } == [slide.id])
        #expect(!WordFinder(boards: model.store.boards()).search("zigzag").contains { $0.id == swing.id })
        #expect(WordFinder(boards: model.store.boards()).search("slide").contains { $0.id == slide.id })
    }

    /// Without any area the child would have no words at all: the tiles show as a grid.
    @Test func aSceneWithNothingToTapIsAGrid() throws {
        let model = makeModel()
        let (board, tile) = try makeScene(model)
        tile.area = nil
        model.open(boardID: board.id)
        #expect(model.snapshot?.scene == nil)
        #expect(model.snapshot?.cells[0][0]?.id == tile.id)
        #expect(WordFinder(boards: model.store.boards()).search("slide").contains { $0.id == tile.id })
    }

    @Test func aPhotoThatCannotBeReadIsAGridWithEveryTile() throws {
        let model = makeModel()
        let (board, tile) = try makeScene(model)
        let other = model.store.addTile(to: board, row: 0, column: 1) { $0.label = "swing"; $0.spokenText = "Swing!" }
        board.photoData = Data("not a picture".utf8)
        model.open(boardID: board.id)
        #expect(model.snapshot?.scene == nil)
        #expect(Set(model.snapshot?.cells.joined().compactMap { $0?.id } ?? []) == [tile.id, other.id])
    }

    // MARK: Layout

    /// The whole photo shows, in the middle, in its own shape.
    @Test(arguments: [CGSize(width: 400, height: 700), CGSize(width: 1300, height: 640), CGSize(width: 500, height: 500)])
    func theWholePhotoFits(space: CGSize) {
        let rect = SceneMetrics.photoRect(CGSize(width: 2048, height: 1536), in: space)
        #expect(CGRect(origin: .zero, size: space).insetBy(dx: -0.01, dy: -0.01).contains(rect))
        #expect(abs(rect.width / rect.height - 2048.0 / 1536) < 0.001)
        #expect(abs(rect.midX - space.width / 2) < 0.01 && abs(rect.midY - space.height / 2) < 0.01)
        #expect(abs(rect.width - space.width) < 0.01 || abs(rect.height - space.height) < 0.01, "As big as it can be")
    }

    /// Partly folded, no part of the photo is on the fold.
    @Test func thePhotoStaysOffTheFold() {
        let size = CGSize(width: 900, height: 600), photo = CGSize(width: 400, height: 300)
        let upright = CGRect(x: 430, y: 0, width: 40, height: 600), flat = CGRect(x: 0, y: 250, width: 900, height: 40)
        #expect(!SceneMetrics.photoRect(photo, in: size, fold: upright).intersects(upright))
        let below = SceneMetrics.photoRect(photo, in: size, fold: flat)
        #expect(!below.intersects(flat))
        #expect(below.minY >= flat.maxY, "The lower part is bigger here")
    }

    @Test func areasFollowThePhoto() {
        let rect = SceneMetrics.rect(of: HumArea(x: 0.5, y: 0.25, width: 0.25, height: 0.5),
                                     in: CGRect(x: 100, y: 200, width: 400, height: 200))
        #expect(rect == CGRect(x: 300, y: 250, width: 100, height: 100))
    }

    /// Where areas overlap, the smallest is on top and gets the tap. Reading order stays the grid's.
    @Test func smallAreasAreOnTop() {
        func cell(_ label: String, _ area: HumArea?) -> BoardSnapshot.Cell {
            .init(id: UUID(), label: label, spokenText: label, linkedBoardExists: false, area: area)
        }
        let placed = SceneMetrics.backToFront([
            cell("bird", HumArea(shape: .oval, x: 0.2, y: 0.2, width: 0.1, height: 0.1)),
            cell("no area", nil),
            cell("tree", HumArea(x: 0.1, y: 0.1, width: 0.5, height: 0.8)),
            cell("nest", HumArea(x: 0.15, y: 0.15, width: 0.2, height: 0.2)),
        ])
        #expect(placed.map(\.cell.label) == ["tree", "nest", "bird"])
        #expect(placed.map(\.order) == [2, 3, 0])
    }

    /// A label stays inside the photo, and is smaller on a low area.
    @Test func labelsFit() {
        let photo = CGRect(x: 0, y: 0, width: 800, height: 600)
        let edge = CGRect(x: 700, y: 100, width: 100, height: 300)
        let width = SceneMetrics.labelWidth(for: edge, in: photo)
        #expect(edge.midX + width / 2 <= photo.maxX && edge.midX - width / 2 >= photo.minX)
        let low = CGRect(x: 100, y: 100, width: 200, height: 70)
        #expect(SceneMetrics.labelSize(for: low, in: photo) < SceneMetrics.labelSize(for: edge, in: photo))
        #expect(SceneMetrics.labelSize(for: .zero, in: photo) >= 11)
    }
}
