// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreData
import CoreGraphics
import Foundation
import HumConfig
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import Hum

/// The child's board always shows and says the newest content, however it changed: pictures are cached
/// between boards, and repairs after iCloud changes wait a moment so a burst needs only one.
@MainActor
@Suite("Board snapshots")
struct SnapshotTests {
    enum Paint { case red, blue }

    /// A one-color picture file of exactly `bytes` bytes (readers ignore what comes after a JPEG's end).
    func picture(_ paint: Paint, bytes: Int = 20_000) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: paint == .red ? 1 : 0, green: 0, blue: paint == .blue ? 1 : 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let jpeg = try #require(context.makeImage().flatMap { ImportMediaTests.encode($0, as: .jpeg) })
        try #require(jpeg.count <= bytes)
        return jpeg + Data(count: bytes - jpeg.count)
    }

    func cell(_ model: AppModel, _ id: UUID) -> BoardSnapshot.Cell? {
        model.snapshot?.cells.joined().compactMap { $0 }.first { $0.id == id }
    }

    /// The color of the picture on a tile the child sees.
    func shown(_ model: AppModel, _ id: UUID) -> Paint? {
        guard let image = cell(model, id)?.image,
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return pixel[0] > pixel[2] ? .red : .blue
    }

    func plainTile(_ model: AppModel) throws -> Tile {
        try #require(model.home.placedTiles.first { $0.linkedBoardID == nil && !$0.spokenText.isEmpty && !$0.isHidden })
    }

    func postRemoteChange() {
        NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
    }

    /// Puts a second tile on `tile`'s spot, as two devices can while offline. The first one keeps it.
    func contest(_ tile: Tile, in model: AppModel) throws -> Tile {
        let other = Tile(label: "other", spokenText: "Other", row: tile.row, column: tile.column)
        model.context.insert(other)
        other.positionUpdatedAt = tile.positionUpdatedAt.addingTimeInterval(60)
        other.board = tile.board
        try model.context.save()
        return other
    }

    // MARK: Pictures and recordings

    @Test func aNewPhotoOfTheSameSizeShows() throws {
        let model = makeModel()
        let tile = try plainTile(model)
        model.store.update(tile) { $0.imageData = try? picture(.red) }
        model.goHome()
        #expect(shown(model, tile.id) == .red)
        // Without a new `updatedAt`, like the SVG conversion or a synced photo.
        tile.imageData = try picture(.blue)
        try model.context.save()
        model.goHome()
        #expect(shown(model, tile.id) == .blue)
        tile.imageData = nil
        model.goHome()
        #expect(cell(model, tile.id) != nil && shown(model, tile.id) == nil)
    }

    @Test func undoReachesTheBoard() throws {
        let model = makeModel()
        let tile = try plainTile(model)
        let id = tile.id
        // Undo a first photo: the tile has none again.
        model.store.update(tile) { $0.imageData = try? picture(.red) }
        model.endEvent()
        model.goHome()
        #expect(shown(model, id) == .red)
        model.store.undo()
        model.goHome()
        #expect(cell(model, id) != nil && shown(model, id) == nil)

        // Undo a delete: the tile comes back as a new object with the photo it had.
        tile.imageData = try picture(.blue)
        try model.context.save()
        model.endEvent()
        model.store.delete(tile)
        model.endEvent()
        model.goHome()
        #expect(cell(model, id) == nil)
        model.store.undo()
        model.goHome()
        #expect(shown(model, id) == .blue)
    }

    @Test func replaceEverythingShowsTheFilesPhoto() throws {
        let model = makeModel()
        let tile = try plainTile(model)
        let id = tile.id
        tile.imageData = try picture(.red)
        try model.context.save()
        model.goHome()
        #expect(shown(model, id) == .red)

        let (document, media) = ConfigBridge.export(boards: model.store.boards())
        let path = try #require(document.boards.flatMap(\.tiles).first { $0.id == id }?.image)
        var changed = media
        changed[path] = try picture(.blue)
        let plan = MergePlanner.plan(existing: document, incoming: document, mode: .replace)
        try ConfigBridge.apply(plan, media: changed, prepared: changed.mapValues { Optional($0) }, in: model.context)
        model.goHome()
        #expect(shown(model, id) == .blue)
    }

    /// Every photo stays on its own tile, though they are decoded side by side.
    @Test func photosStayOnTheirOwnTiles() throws {
        let model = makeModel()
        let tiles = model.home.placedTiles.filter { !$0.isHidden }
        try #require(tiles.count > 3)
        for (i, tile) in tiles.enumerated() {
            // One tile has a file that isn't a picture.
            tile.imageData = i == 1 ? Data([1, 2, 3]) : try picture(i.isMultiple(of: 2) ? .red : .blue)
        }
        model.goHome()
        for (i, tile) in tiles.enumerated() {
            #expect(shown(model, tile.id) == (i == 1 ? nil : i.isMultiple(of: 2) ? .red : .blue))
        }
    }

    /// Same length and same start: only the end of the recording is different.
    @Test func aRecordingThatOnlyDiffersLateGetsANewKey() {
        let id = UUID()
        let first = Data(count: 50_001)
        for changed in [49_000, 50_000] {
            var second = first
            second[changed] = 1
            #expect(AppModel.recordingKey(id, first) != AppModel.recordingKey(id, second))
        }
        // The key depends on the bytes, not on where they are in memory.
        #expect(AppModel.recordingKey(id, (Data([9]) + first).dropFirst()) == AppModel.recordingKey(id, first))
        #expect(AppModel.recordingKey(id, Data()) == AppModel.recordingKey(id, Data()))
    }

    // MARK: Changes from other devices

    @Test func aSyncedPhotoAndRecordingReachTheBoard() async throws {
        let model = makeModel()
        let id = try plainTile(model).id
        try plainTile(model).imageData = picture(.red)
        try model.context.save()
        model.goHome()
        model.observeRemoteChanges()
        #expect(shown(model, id) == .red && cell(model, id)?.recordingKey == nil)

        // iCloud writes through a context of its own.
        let audio = try recordingData()
        let other = ModelContext(model.container)
        let synced = try #require(try other.fetch(FetchDescriptor<Tile>(predicate: #Predicate { $0.id == id })).first)
        synced.imageData = try picture(.blue)
        synced.audioData = audio
        try other.save()
        postRemoteChange()

        let key = AppModel.recordingKey(id, audio)
        #expect(await eventually { shown(model, id) == .blue && cell(model, id)?.recordingKey == key })
    }

    @Test func aBurstOfChangesIsRepairedOnceAndNoneIsLost() async throws {
        let model = makeModel()
        model.positionRepairDelay = .milliseconds(200)
        model.observeRemoteChanges()
        let tile = try plainTile(model)

        let first = try contest(tile, in: model)
        for _ in 0..<20 { postRemoteChange() }
        #expect(first.row != nil, "the repair waits for the rest of the burst")
        #expect(await eventually { first.row == nil })
        #expect(tile.row != nil && cell(model, tile.id) != nil, "the tile that was there keeps its spot")

        // A change after that repair gets one of its own.
        let second = try contest(tile, in: model)
        postRemoteChange()
        #expect(await eventually { second.row == nil })
        #expect(tile.row != nil)
    }

    /// iCloud can deliver a tile size change in parts: some tiles first, then the board and the rest. Nothing
    /// goes to the tray meanwhile, because that would sync back and undo the parent's change.
    @Test func aTileSizeChangeThatArrivesInPartsLosesNoTile() throws {
        let model = makeModel()
        let home = model.home
        let (oldRows, newColumns) = (home.rows, home.columns + 2)
        let tiles = home.placedTiles.sorted { ($0.row!, $0.column!) < ($1.row!, $1.column!) }
        let (spots, newRows) = model.store.reflowedSpots(home, columns: newColumns)
        model.observeRemoteChanges()

        func arrive(_ part: [Tile]) throws {
            for tile in part {
                let spot = try #require(spots[tile.id])
                guard spot.row != tile.row || spot.column != tile.column else { continue }
                (tile.row, tile.column, tile.positionUpdatedAt) = (spot.row, spot.column, .now)
            }
            try model.context.save()
            postRemoteChange()
            model.goHome()  // a board never shows before the waiting repair
        }
        try arrive(Array(tiles.prefix(tiles.count / 2)))
        #expect(tiles.allSatisfy { $0.row != nil && $0.column != nil })
        #expect(home.rows == oldRows)

        (home.columns, home.rows) = (newColumns, newRows)
        try arrive(Array(tiles.dropFirst(tiles.count / 2)))
        for tile in tiles {
            #expect(tile.row == spots[tile.id]?.row && tile.column == spots[tile.id]?.column)
        }
        #expect(home.rows == newRows)
    }

    /// A download that stopped halfway (no internet) holds the repair until one succeeds.
    @Test func clashingTilesWaitForAnUnfinishedDownload() async throws {
        let model = makeModel()
        model.positionRepairDelay = .milliseconds(200)
        model.observeRemoteChanges()
        let other = try contest(try plainTile(model), in: model)
        model.sync.record(.import, end: nil, succeeded: false, error: nil)
        model.sync.record(.import, end: .now, succeeded: false, error: "offline")
        postRemoteChange()
        try await Task.sleep(for: .seconds(1))
        #expect(other.row != nil)
        model.sync.record(.import, end: .now, succeeded: true, error: nil)
        #expect(await eventually { other.row == nil })
    }

    /// A backup made before the repair still opens, with every tile in it.
    @Test func anExportWithClashingTilesIsValid() throws {
        let model = makeModel()
        let tile = try plainTile(model)
        let clashing = try contest(tile, in: model)
        let outside = Tile(label: "outside", spokenText: "Outside", row: 0, column: model.home.columns)
        model.context.insert(outside)
        outside.board = model.home
        try model.context.save()
        let document = ConfigBridge.export(boards: model.store.boards()).document
        #expect(!HumValidator.semanticIssues(in: document).contains { $0.severity == .error })
        let exported = Set(document.boards.flatMap(\.tiles).map(\.id))
        #expect(exported.isSuperset(of: [tile.id, clashing.id, outside.id]))
        #expect(clashing.row == tile.row && outside.column == model.home.columns, "the board itself doesn't change")
    }

    @Test func aBoardOpenedBeforeTheRepairIsRepairedFirst() throws {
        let model = makeModel()
        model.observeRemoteChanges()
        let tile = try plainTile(model)
        let other = try contest(tile, in: model)
        // A second Home as well (the starter board of a device that just joined).
        let newer = Board(name: "Family", rows: 2, columns: 2, isHome: true)
        newer.createdAt = .now.addingTimeInterval(60)
        model.context.insert(newer)
        try model.context.save()
        postRemoteChange()
        model.goHome()
        #expect(other.isDeleted || other.row != nil, "a clash of tiles waits until iCloud is quiet")
        #expect(model.store.boards().filter(\.isHome).map(\.id) == [newer.id])
        #expect(model.snapshot?.boardID == newer.id)
    }

    // MARK: Navigation

    @Test func withoutAHomeTheOldestBoardShows() throws {
        let model = makeModel(starter: false)
        #expect(model.homeBoardID == nil)
        for (name, age) in [("New", 10.0), ("Old", 1000), ("Middle", 100)] {
            let board = Board(name: name, rows: 2, columns: 2)
            board.createdAt = .now.addingTimeInterval(-age)
            model.context.insert(board)
        }
        model.goHome()
        #expect(model.snapshot?.name == "Old")
    }

    @Test func onlyLinksToExistingBoardsOpen() throws {
        let model = makeModel()
        let tiles = model.home.placedTiles.filter { !$0.isHidden }
        try #require(tiles.count >= 2)
        let folder = model.store.makeFolder(named: "Food", for: tiles[0], rows: 2, columns: 2)
        tiles[1].linkedBoardID = UUID()
        try model.context.save()
        model.goHome()
        #expect(cell(model, tiles[0].id)?.linkedBoardExists == true)
        #expect(cell(model, tiles[1].id)?.linkedBoardExists == false)
        model.open(boardID: folder.id)
        #expect(model.snapshot?.boardID == folder.id, "the board is there as soon as `open` returns")
    }

    /// The phrases one tap away get ready too, so a folder's first tap doesn't wait.
    @Test func phrasesOnLinkedBoardsGetReady() async throws {
        let model = makeModel()
        let phrase = "Linked phrase \(UUID().uuidString)"
        let folder = model.store.makeFolder(named: "Food", for: try plainTile(model), rows: 2, columns: 2)
        try model.store.addTile(to: folder, row: 0, column: 0, label: "x", spokenText: phrase)
        // Clips already in memory (Home) or on disk (the linked phrase): nothing has to be synthesized.
        let clip = [Float](repeating: 0.1, count: 4800)
        for tile in model.home.placedTiles {
            model.speech.cache.insert(PCMClip(samples: clip), for: model.speech.key(for: tile.spokenText))
        }
        model.speech.cache.saveToDisk(clip, key: model.speech.key(for: phrase))
        model.goHome()
        #expect(await eventually { model.speech.isReady(phrase) })
    }
    /// A child who has already opened another board doesn't need the last board's links any more. Asking
    /// for them late would also make the speech service think that the old board is on screen.
    @Test(arguments: [0, 30]) func linksOfABoardThatWasLeftAreDropped(afterMilliseconds: Int) async throws {
        let model = makeModel(starter: false)
        let home = model.store.createBoard(name: "Home", rows: 5, columns: 4)
        var folders: [Board] = []
        var phrases: [String] = []
        // Enough folders that Home's links are still being read after 30 ms.
        for number in 0..<20 {
            let folder = model.store.addFolder(named: "Folder \(number)", on: home, rows: 2, columns: 2)
            let phrase = "Folder phrase \(UUID().uuidString)"
            try model.store.addTile(to: folder, row: 0, column: 0, label: "x", spokenText: phrase)
            model.speech.cache.saveToDisk([Float](repeating: 0.1, count: 4800), key: model.speech.key(for: phrase))
            folders.append(folder)
            phrases.append(phrase)
        }
        model.goHome()
        if afterMilliseconds > 0 { try await Task.sleep(for: .milliseconds(afterMilliseconds)) }
        model.open(boardID: folders[0].id)
        #expect(await eventually { model.speech.isReady(phrases[0]) })
        try await Task.sleep(for: .seconds(1))
        #expect(!phrases.dropFirst().contains(where: model.speech.isReady), "only Home links to these, and Home was left")
        model.goHome()
        #expect(await eventually { phrases.allSatisfy(model.speech.isReady) })
    }

    /// Deleting boards while they are being read ahead of time (a parent's edit, a synced change).
    @Test func linkedBoardsCanBeDeletedWhileTheyAreRead() async throws {
        let model = makeModel(starter: false)
        let home = model.store.createBoard(name: "Home", rows: 5, columns: 4)
        let folders = try (0..<20).map { number in
            let folder = model.store.addFolder(named: "Folder \(number)", on: home, rows: 2, columns: 2)
            try model.store.addTile(to: folder, row: 0, column: 0, label: "x", spokenText: "")
            return folder
        }
        model.goHome()
        for folder in folders {
            try await Task.sleep(for: .milliseconds(5))
            try model.store.delete(folder)
        }
        try await Task.sleep(for: .milliseconds(300))
        model.goHome()
        #expect(model.snapshot?.cells.joined().compactMap { $0 }.contains(where: \.linkedBoardExists) == false)
    }
}
