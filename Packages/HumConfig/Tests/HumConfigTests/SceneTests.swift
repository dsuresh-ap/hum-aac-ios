// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import HumConfig

/// Photo scenes in the file format: a board with a photo, whose tiles are areas of it.
@Suite("Photo scenes")
struct SceneTests {
    let homeID = UUID(), park = UUID()
    let slide = UUID(), swing = UUID()
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    let slideArea = HumArea(shape: .oval, x: 0.1, y: 0.2, width: 0.3, height: 0.25)

    func scene(photo: String? = "media/park.jpg", isHome: Bool = false) -> HumDocument {
        HumDocument(boards: [
            HumBoard(id: homeID, name: "Home", rows: 1, columns: 2, isHome: !isHome),
            HumBoard(id: park, name: "Park", rows: 1, columns: 2, isHome: isHome, photo: photo, hideOutlines: true, tiles: [
                HumTile(id: slide, label: "slide", spokenText: "Let's go down the slide!", row: 0, column: 0, area: slideArea),
                HumTile(id: swing, label: "swing", spokenText: "Push me!", row: 0, column: 1,
                        area: HumArea(x: 0.6, y: 0.1, width: 0.4, height: 0.5)),
            ]),
        ])
    }

    func problems(_ document: HumDocument) throws -> [ConfigProblem] {
        HumConfigLoader.validate(try document.encodedJSON()).map(\.problem).filter {
            if case .missingPhoto = $0 { false } else { true }
        }
    }

    @Test func aSceneAndItsPhotoRoundTripInAPackage() throws {
        let packed = try HumPackage.write(scene(), media: ["media/park.jpg": jpeg])
        let loaded = try HumConfigLoader.load(packed)
        #expect(loaded.document == scene())
        #expect(loaded.media == ["media/park.jpg": jpeg])
        #expect(loaded.warnings.isEmpty)
    }

    /// Later versions may add shapes. Their files must still open here, and keep what isn't understood.
    @Test func aNewerShapeOpensAndIsKept() throws {
        var document = scene()
        let points = JSONValue.array([.number(0.1), .number(0.2)])
        document.boards[1].tiles[0].area = HumArea(shape: .init(rawValue: "polygon"), x: 0, y: 0, width: 0.5, height: 0.5,
                                                   extra: ["points": points])
        let read = try HumConfigLoader.loadJSON(try document.encodedJSON()).document
        #expect(read == document)
        #expect(read.boards[1].tiles[0].area?.contains(x: 0.01, y: 0.01) == true, "works as its box")
    }

    @Test func ovalsAndBoxesContainTheRightPoints() {
        let box = HumArea(x: 0.2, y: 0.2, width: 0.4, height: 0.2)
        let oval = HumArea(shape: .oval, x: 0.2, y: 0.2, width: 0.4, height: 0.2)
        for area in [box, oval] {
            #expect(area.contains(x: 0.4, y: 0.3) && area.contains(x: 0.2, y: 0.3))
            #expect(!area.contains(x: 0.61, y: 0.3) && !area.contains(x: 0.4, y: 0.19))
        }
        #expect(box.contains(x: 0.21, y: 0.21) && !oval.contains(x: 0.21, y: 0.21), "an oval has no corners")
    }

    @Test func problemsAreFound() throws {
        #expect(try problems(scene()).isEmpty)
        var outside = scene()
        outside.boards[1].tiles[0].area?.x = 0.9
        #expect(try problems(outside) == [.areaOutsidePhoto(.tile("slide"))])
        var none = scene()
        none.boards[1].tiles[0].area = nil
        #expect(try problems(none) == [.noArea(.tile("slide"), board: .board("Park"))])
        // The setup must still open: an older Hum can make a scene Home.
        #expect(try HumConfigLoader.loadJSON(try scene(isHome: true).encodedJSON()).warnings.map(\.problem)
            .contains(.homeIsAScene(.board("Park"))))
        let loaded = try HumConfigLoader.load(try HumPackage.write(scene(), media: [:]))
        #expect(loaded.warnings.map(\.problem) == [.missingPhoto(.board("Park"), path: "media/park.jpg")])
    }

    @Test func aBadAreaIsRefused() throws {
        for bad in [#"{"x": 1.5, "y": 0, "width": 0.1, "height": 0.1}"#, #"{"x": 0, "y": 0, "width": 0, "height": 0.1}"#,
                    #"{"x": 0, "y": 0, "width": 0.1}"#, #""middle""#] {
            let json = """
                {"formatVersion": 1, "boards": [{"id": "\(park)", "name": "Park", "rows": 1, "columns": 2, "photo": "media/p.jpg",
                 "tiles": [{"id": "\(slide)", "label": "slide", "spokenText": "Slide!", "row": 0, "column": 0, "area": \(bad)}]}]}
                """
            #expect(throws: HumConfigError.self) { try HumConfigLoader.loadJSON(Data(json.utf8)) }
        }
    }

    // MARK: Merge and replace

    @Test func aMergeAddsANewScene() {
        let mine = HumDocument(boards: [HumBoard(id: homeID, name: "Home", rows: 1, columns: 2, isHome: true)])
        #expect(MergePlanner.plan(existing: mine, incoming: scene(), mode: .merge).result.boards[1] == scene().boards[1])
    }

    /// Where things are in the photo is part of what the child learned: a merge leaves it alone.
    @Test func aMergeKeepsASceneThatIsAlreadyHere() {
        var incoming = scene(photo: "media/other.jpg")
        incoming.boards[1].hideOutlines = false
        incoming.boards[1].tiles[0].area = HumArea(x: 0.5, y: 0.5, width: 0.1, height: 0.1)
        incoming.boards[1].tiles[0].spokenText = "Wheee!"
        let board = MergePlanner.plan(existing: scene(), incoming: incoming, mode: .merge).result.boards[1]
        #expect(board.photo == "media/park.jpg" && board.hideOutlines)
        #expect(board.tiles[0].area == slideArea)
        #expect(board.tiles[0].spokenText == "Wheee!")
    }

    /// An older Hum dropped the photo. Importing the file again after an update makes it a scene again.
    @Test func aMergeMakesAGridASceneAgain() {
        var mine = scene(photo: nil)
        mine.boards[1].hideOutlines = false
        mine.boards[1].tiles[0].area = nil
        let result = MergePlanner.plan(existing: mine, incoming: scene(), mode: .merge).result
        #expect(result == scene())
    }

    @Test func aMergeNeverMakesHomeAScene() {
        var mine = scene(photo: nil, isHome: true)
        mine.boards.removeFirst()
        let result = MergePlanner.plan(existing: mine, incoming: scene(), mode: .merge).result
        #expect(result.boards.first { $0.id == park }?.photo == nil)
    }

    @Test func aTileOnAnotherBoardGetsNoArea() {
        var mine = scene()
        var tile = mine.boards[1].tiles.removeFirst()
        tile.area = nil
        mine.boards[0].tiles = [tile]
        let result = MergePlanner.plan(existing: mine, incoming: scene(), mode: .merge).result
        #expect(result.boards[0].tiles[0].area == nil, "the area belongs to the Park photo")
    }

    @Test func replaceCountsAMovedAreaAsAMove() {
        var incoming = scene()
        incoming.boards[1].tiles[0].area?.x = 0.3
        let summary = MergePlanner.plan(existing: scene(), incoming: incoming, mode: .replace).summary
        #expect(summary.movedTiles == 1 && summary.changedTiles == 0)
    }

    // MARK: Files that went through an older Hum

    @Test func fieldsKeptAsUnknownAreReadAgain() throws {
        let area = try JSONValue.parse(try JSONEncoder().encode(slideArea))
        var tile = scene().boards[1].tiles[0]
        tile.area = nil
        tile.extra = ["area": area, "note": .string("mine")]
        let read = tile.readingKnownExtras()
        #expect(read.area == slideArea && read.extra == ["note": .string("mine")])
        tile.extra["area"] = .string("nonsense")
        #expect(tile.readingKnownExtras().area == nil && tile.readingKnownExtras().extra == ["note": .string("mine")])

        var board = scene(photo: nil).boards[1]
        board.hideOutlines = false
        board.extra = ["photo": .string("media/park.jpg"), "hideOutlines": .bool(true)]
        #expect(board.readingKnownExtras() == scene().boards[1])
    }
}
