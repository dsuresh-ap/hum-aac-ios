// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import HumConfig

/// Converts between SwiftData models and the open config format.
///
/// Every import path (starter board, files, AI, App Intents) goes through
/// `MergePlanner` → `ConfigBridge.apply`, so the motor-plan rules live in one place.
enum ConfigBridge {
    /// Media path used when exporting a tile's photo or recording, or a scene's photo.
    static func imagePath(for id: UUID) -> String { "media/\(id.uuidString.lowercased()).jpg" }
    static func audioPath(for id: UUID) -> String { "media/\(id.uuidString.lowercased()).m4a" }

    // MARK: Export (SwiftData → HumDocument)

    /// The whole setup as a document plus its media. Unplaced tiles have no grid spot, so they are
    /// left out of the file (the parent places them first).
    static func export(boards: [Board]) -> (document: HumDocument, media: [String: Data]) {
        var media: [String: Data] = [:]
        let humBoards = boards.sorted { ($0.isHome ? 0 : 1, $0.createdAt) < ($1.isHome ? 0 : 1, $1.createdAt) }.map { board in
            let (placed, rows) = exportSpots(board)
            let tiles = placed
                .map { tile, row, column -> HumTile in
                    var image: String?
                    var audio: String?
                    if let data = tile.imageData {
                        image = imagePath(for: tile.id)
                        media[image!] = data
                    }
                    if let data = tile.audioData {
                        audio = audioPath(for: tile.id)
                        media[audio!] = data
                    }
                    return HumTile(
                        id: tile.id, label: tile.label, spokenText: tile.spokenText,
                        row: row, column: column, function: tile.function,
                        color: tile.colorHex, linkedBoardID: tile.linkedBoardID, hidden: tile.isHidden,
                        image: image, audio: audio, symbol: tile.symbol,
                        imageCredit: image == nil ? nil : tile.imageCredit, area: tile.area,
                        extra: decodeExtra(tile.extraJSON)).readingKnownExtras()
                }
            var humBoard = HumBoard(id: board.id, name: board.name, rows: rows, columns: board.columns,
                                    isHome: board.isHome, hideOutlines: board.hideOutlines, tiles: tiles,
                                    extra: decodeExtra(board.extraJSON)).readingKnownExtras()
            // Set last: an older Hum may have kept the path of a photo that it didn't store.
            humBoard.photo = nil
            if let data = board.photoData {
                let path = imagePath(for: board.id)
                humBoard.photo = path
                media[path] = data
            }
            return humBoard
        }
        return (HumDocument(boards: humBoards), media)
    }

    /// Every placed tile with a spot that a file allows, in reading order. Until iCloud's changes are repaired,
    /// two tiles can share a spot or sit outside the grid. In the file those go to the next empty spots, so
    /// the file always opens again. Nothing changes on the board.
    private static func exportSpots(_ board: Board) -> (tiles: [(tile: Tile, row: Int, column: Int)], rows: Int) {
        var placed: [(tile: Tile, row: Int, column: Int)] = []
        var homeless: [Tile] = []
        var taken = Set<Int>()
        var rows = board.rows
        let sorted = board.placedTiles.sorted { ($0.row ?? 0, $0.column ?? 0) < ($1.row ?? 0, $1.column ?? 0) }
        for tile in sorted {
            if let row = tile.row, let column = tile.column, (0..<rows).contains(row), (0..<board.columns).contains(column),
               taken.insert(row * board.columns + column).inserted {
                placed.append((tile, row, column))
            } else {
                homeless.append(tile)
            }
        }
        guard !homeless.isEmpty else { return (placed, rows) }
        var spots = (0..<HumValidator.rowRange.upperBound * board.columns).filter { !taken.contains($0) }.makeIterator()
        for tile in homeless {
            guard let spot = spots.next() else { break }
            let row = spot / board.columns
            rows = max(rows, row + 1)
            placed.append((tile, row, spot % board.columns))
        }
        return (placed.sorted { ($0.row, $0.column) < ($1.row, $1.column) }, rows)
    }

    // MARK: Apply (MergePlanner.Plan → SwiftData)

    /// One picture from a package, ready to store: resized and flattened like photos added in the app
    /// (`normalizedImportImage`). SVG that can't be drawn here yet (iOS) is kept as is and drawn right
    /// after the import. Nil if it isn't a picture.
    nonisolated static func preparedPicture(_ raw: Data) -> Data? {
        ImageProcessing.normalizedImportImage(raw) ?? (ImageProcessing.isSVG(raw) ? raw : nil)
    }

    /// Like `preparedPicture`, for the photo of a photo scene: bigger, and never SVG on iOS.
    nonisolated static func preparedPhoto(_ raw: Data) -> Data? {
        ImageProcessing.normalizedImportImage(raw, maxPixels: ImageProcessing.maxScenePixelSize)
    }

    /// Where `preparePictures` keeps a scene photo: not under its path, in case a tile uses the same file.
    nonisolated private static func photoKey(_ path: String) -> String { "scene:" + path }

    /// The package's scene photos that `plan` uses, by path.
    nonisolated private static func photoPaths(in plan: MergePlanner.Plan, media: [String: Data]) -> [String] {
        Array(Set(plan.result.boards.compactMap(\.photo).filter { media[$0] != nil })).sorted()
    }

    /// The package's tile pictures that `plan` uses, by path.
    nonisolated static func picturePaths(in plan: MergePlanner.Plan, media: [String: Data]) -> [String] {
        let tiles = plan.result.boards.flatMap(\.tiles) + plan.unplaced.map(\.tile)
        return Array(Set(tiles.compactMap(\.image).filter { media[$0] != nil })).sorted()
    }

    /// Prepares every picture `plan` uses, several at a time off the main thread (a big setup can have
    /// well over a thousand). `progress` gets (done, total) on the main actor after each one.
    /// On iOS, SVG symbols are drawn here too (with WebKit, a few at a time), so the boards have their
    /// pictures as soon as the import finishes.
    @MainActor
    static func preparePictures(for plan: MergePlanner.Plan, media: [String: Data],
                                progress: (Int, Int) -> Void) async -> [String: Data?] {
        let jobs = picturePaths(in: plan, media: media).map { (path: $0, isPhoto: false) }
            + photoPaths(in: plan, media: media).map { (path: $0, isPhoto: true) }
        var prepared: [String: Data?] = [:]
        var done = 0
        var svgs: [String] = []
        progress(0, jobs.count)
        await withTaskGroup(of: (String, Data?).self) { group in
            var next = jobs.makeIterator()
            func addNext() {
                guard let (path, isPhoto) = next.next(), let raw = media[path] else { return }
                group.addTask { isPhoto ? (photoKey(path), preparedPhoto(raw)) : (path, preparedPicture(raw)) }
            }
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
            for await (path, data) in group {
                prepared[path] = data
                if let data, ImageProcessing.isSVG(data) {
                    svgs.append(path)
                } else {
                    done += 1
                    progress(done, jobs.count)
                }
                addNext()
            }
        }
        #if canImport(UIKit)
        // Three at a time: each one is drawn by a web view on the main thread.
        for start in stride(from: 0, to: svgs.count, by: 3) {
            let batch: [(String, Data)] = svgs[start..<min(start + 3, svgs.count)].compactMap { path in
                (prepared[path] ?? nil).map { (path, $0) }
            }
            async let a = render(batch, 0)
            async let b = render(batch, 1)
            async let c = render(batch, 2)
            for (path, jpeg) in await [a, b, c].compactMap({ $0 }) {
                prepared[path] = .some(jpeg)  // nil if it can't be drawn: no picture beats a broken one
                done += 1
                progress(done, jobs.count)
            }
        }
        #endif
        return prepared
    }

    #if canImport(UIKit)
    @MainActor
    private static func render(_ batch: [(String, Data)], _ index: Int) async -> (String, Data?)? {
        guard index < batch.count else { return nil }
        return (batch[index].0, await ImageProcessing.tileImageDataAllowingSVG(from: batch[index].1))
    }
    #endif

    /// Writes a planned import into SwiftData. Media is only set when the package contains it.
    /// `prepared` holds pictures already processed by `preparePictures`; others are processed here.
    @MainActor
    static func apply(_ plan: MergePlanner.Plan, media: [String: Data], prepared: [String: Data?] = [:],
                      in context: ModelContext) throws {
        // Each file once, even if several tiles use it.
        var pictures = prepared
        func picture(_ path: String) -> Data? {
            if let done = pictures[path] { return done }
            guard let raw = media[path] else { return nil }
            let ready = preparedPicture(raw)
            pictures[path] = ready
            return ready
        }
        let allBoards = try context.fetch(FetchDescriptor<Board>())
        let allTiles = try context.fetch(FetchDescriptor<Tile>())
        // If sync ever produced duplicates, the first one wins; the resolver cleans up later.
        var boardsByID: [UUID: Board] = [:]
        for board in allBoards where boardsByID[board.id] == nil { boardsByID[board.id] = board }
        var tilesByID: [UUID: Tile] = [:]
        for tile in allTiles where tilesByID[tile.id] == nil { tilesByID[tile.id] = tile }
        let now = Date.now

        func upsertTile(_ humTile: HumTile, on board: Board, placed: Bool) {
            let tile = tilesByID[humTile.id] ?? {
                let t = Tile(id: humTile.id, label: humTile.label, spokenText: humTile.spokenText, row: nil, column: nil)
                context.insert(t)
                tilesByID[humTile.id] = t
                return t
            }()
            tile.label = humTile.label
            tile.spokenText = humTile.spokenText
            tile.function = humTile.function
            tile.colorHex = humTile.color
            tile.linkedBoardID = humTile.linkedBoardID
            tile.isHidden = humTile.hidden
            tile.symbol = humTile.symbol
            tile.area = humTile.area
            tile.extraJSON = encodeExtra(humTile.extra)
            // A file that isn't a readable picture never replaces the tile's current one.
            // The credit comes with the picture it describes.
            if let path = humTile.image, let data = picture(path) {
                tile.imageData = data
                tile.imageCredit = humTile.imageCredit
            }
            if let path = humTile.audio, let data = media[path] { tile.audioData = data }
            let newRow = placed ? humTile.row : nil
            let newColumn = placed ? humTile.column : nil
            if tile.row != newRow || tile.column != newColumn {
                tile.row = newRow
                tile.column = newColumn
                tile.positionUpdatedAt = now
            }
            if tile.board?.id != board.id { tile.board = board }
            tile.updatedAt = now
        }

        for humBoard in plan.result.boards {
            let board = boardsByID[humBoard.id] ?? {
                let b = Board(id: humBoard.id, name: humBoard.name, rows: humBoard.rows, columns: humBoard.columns)
                context.insert(b)
                boardsByID[humBoard.id] = b
                return b
            }()
            board.name = humBoard.name
            board.rows = humBoard.rows
            board.columns = humBoard.columns
            board.isHome = humBoard.isHome
            board.hideOutlines = humBoard.hideOutlines
            if let path = humBoard.photo {
                // A merge never changes the photo of a scene that's already here (see MergePlanner), even if
                // the file has a photo with the same name.
                if plan.mode == .replace || board.photoData == nil {
                    board.photoData = prepared[photoKey(path)] ?? media[path].flatMap(preparedPhoto)
                }
            } else if plan.mode == .replace {
                board.photoData = nil
            }
            board.extraJSON = encodeExtra(humBoard.extra)
            board.updatedAt = now
            for humTile in humBoard.tiles { upsertTile(humTile, on: board, placed: true) }
        }
        for item in plan.unplaced {
            guard let board = boardsByID[item.boardID] else { continue }
            upsertTile(item.tile, on: board, placed: false)
        }

        if plan.mode == .replace {
            let keepBoards = Set(plan.result.boards.map(\.id))
            let keepTiles = Set(plan.result.boards.flatMap { $0.tiles.map(\.id) })
            for tile in allTiles where !keepTiles.contains(tile.id) { context.delete(tile) }
            for board in allBoards where !keepBoards.contains(board.id) { context.delete(board) }
        }
        try context.save()
    }

    // MARK: Unknown-field storage

    static func encodeExtra(_ extra: [String: JSONValue]) -> Data? {
        extra.isEmpty ? nil : try? JSONEncoder().encode(extra)
    }

    static func decodeExtra(_ data: Data?) -> [String: JSONValue] {
        guard let data else { return [:] }
        return (try? JSONDecoder().decode([String: JSONValue].self, from: data)) ?? [:]
    }
}
