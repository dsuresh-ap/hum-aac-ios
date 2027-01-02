// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import HumConfig

/// Repairs what iCloud sync can produce, without ever moving a tile on its own.
///
/// CloudKit merges each field "last edit wins", which keeps words and photos right, but two devices can
/// still disagree about *positions* (both put a new tile in the same empty spot while offline), or
/// both create the same record. This runs after every remote change. It is deterministic, so every
/// device reaches the same answer.
///
/// Spots (3) wait until iCloud has been quiet for a while (`AppModel.schedulePositionRepair`). A tile size
/// change moves many tiles and its parts can arrive apart, so a clash may be gone a moment later. A repair
/// made too early would sync back and undo the parent's change.
///
/// 1. Duplicate boards/tiles with the same `id`: keep the oldest record, delete the copies.
/// 2. More than one Home: a family's own Home beats Hum's starter board, then the newest Home wins
///    (so the latest import or setup is the one every device keeps). A device that joins sync uploads
///    the boards it already had, often just the starter; if that starter was never changed it holds
///    none of the family's work, so it is removed instead of lingering as a second "Home".
/// 3. Two tiles in one spot: the tile that has been there longer (older `positionUpdatedAt`, then
///    older `createdAt`, then smaller id) keeps the spot. The other goes to the "needs a spot" tray
///    for a parent to place. Nothing is pushed into another spot.
@MainActor
enum SyncResolver {
    struct Report: Equatable {
        var removedDuplicates = 0
        var fixedHomes = 0
        var removedStarterBoards = 0
        var unplacedTiles = 0
        var isEmpty: Bool { self == Report() }
    }

    /// - Parameter positions: false leaves tiles that clash or sit outside the grid for a later repair.
    @discardableResult
    static func resolve(in context: ModelContext, positions: Bool = true) -> Report {
        var report = Report()
        let boards = (try? context.fetch(FetchDescriptor<Board>())) ?? []
        let tiles = (try? context.fetch(FetchDescriptor<Tile>())) ?? []
        // Keep every tile alive to the end. The context lets go of tiles nobody holds, and `board.tiles`
        // would then load them all again, pictures included, one board at a time.
        defer { withExtendedLifetime(tiles) {} }

        removeDuplicates(boards, tiles, in: context, report: &report)
        var liveBoards = ((try? context.fetch(FetchDescriptor<Board>())) ?? []).filter { !$0.isDeleted }
        keepOneHome(liveBoards, in: context, report: &report)
        liveBoards.removeAll { $0.isDeleted }

        if positions { keepOneTilePerSpot(liveBoards, report: &report) }

        if !report.isEmpty { try? context.save() }
        return report
    }

    /// 1. Duplicates by stable id.
    private static func removeDuplicates(_ boards: [Board], _ tiles: [Tile], in context: ModelContext, report: inout Report) {
        for group in Dictionary(grouping: boards, by: \.id).values where group.count > 1 {
            let sorted = group.sorted(by: older)
            guard let kept = sorted.first else { continue }
            for copy in sorted.dropFirst() {
                // Move the copy's tiles to the kept board before deleting it, so nothing is lost.
                for tile in copy.tiles ?? [] { tile.board = kept }
                context.delete(copy)
                report.removedDuplicates += 1
            }
        }
        for group in Dictionary(grouping: tiles, by: \.id).values where group.count > 1 {
            for copy in group.sorted(by: older).dropFirst() {
                context.delete(copy)
                report.removedDuplicates += 1
            }
        }
    }

    /// 2. One Home. Can delete some of `boards` (untouched starter boards).
    private static func keepOneHome(_ boards: [Board], in context: ModelContext, report: inout Report) {
        let homes = boards.filter(\.isHome).sorted(by: preferredHome)
        for extra in homes.dropFirst() {
            extra.isHome = false
            report.fixedHomes += 1
            if StarterBoard.isUntouched(extra) {
                // The starter's folders go too, if they're untouched and nothing else opens them.
                let folderIDs = Set((extra.tiles ?? []).compactMap(\.linkedBoardID))
                let otherLinks = Set(boards.filter { $0 !== extra }.flatMap { $0.tiles ?? [] }
                    .filter { !$0.isDeleted }.compactMap(\.linkedBoardID))
                let folders = boards.filter {
                    folderIDs.contains($0.id) && !otherLinks.contains($0.id) && !$0.isHome && StarterBoard.isUntouched($0)
                }
                for board in [extra] + folders {
                    for tile in board.tiles ?? [] { context.delete(tile) }
                    context.delete(board)
                    report.removedStarterBoards += 1
                }
            }
        }
    }

    /// 3. One tile per spot. (No force-unwraps: this runs on data from other devices.)
    private static func keepOneTilePerSpot(_ boards: [Board], report: inout Report) {
        for board in boards {
            var bySpot: [String: [Tile]] = [:]
            for tile in board.tiles ?? [] where !tile.isDeleted {
                guard let row = tile.row, let column = tile.column else { continue }
                if row >= board.rows, row < HumValidator.rowRange.upperBound, column < board.columns, column >= 0 {
                    // Below the last row: another device added a row (its row count may sync later).
                    board.rows = row + 1
                    bySpot["\(row),\(column)", default: []].append(tile)
                } else if row >= board.rows || column >= board.columns || row < 0 || column < 0 {
                    // Outside the grid (another device changed the tile size): wait in the tray.
                    tile.row = nil
                    tile.column = nil
                    report.unplacedTiles += 1
                } else {
                    bySpot["\(row),\(column)", default: []].append(tile)
                }
            }
            for group in bySpot.values where group.count > 1 {
                guard let keeper = group.sorted(by: keepsSpot).first else { continue }
                for loser in group where loser !== keeper {
                    loser.row = nil
                    loser.column = nil
                    report.unplacedTiles += 1
                }
            }
        }
    }

    // Only synced values are compared, so every device makes the same choice.

    /// Which of two Homes stays Home: not the starter board, then the newest, then the smaller id.
    private static func preferredHome(_ a: Board, _ b: Board) -> Bool {
        let starterIDs = StarterBoard.homeIDs
        let (aStarter, bStarter) = (starterIDs.contains(a.id), starterIDs.contains(b.id))
        if aStarter != bStarter { return bStarter }
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }

    private static func older(_ a: Board, _ b: Board) -> Bool {
        (a.createdAt, a.updatedAt) < (b.createdAt, b.updatedAt)
    }

    private static func older(_ a: Tile, _ b: Tile) -> Bool {
        (a.createdAt, a.updatedAt) < (b.createdAt, b.updatedAt)
    }

    /// Who keeps a contested spot: whoever was placed there first.
    private static func keepsSpot(_ a: Tile, _ b: Tile) -> Bool {
        if a.positionUpdatedAt != b.positionUpdatedAt { return a.positionUpdatedAt < b.positionUpdatedAt }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}
