// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import HumConfig

// SwiftData models. They are CloudKit-compatible from day one, so iCloud sync (M4) needs no migration:
// - every attribute is optional or has a default
// - no @Attribute(.unique) (CloudKit can't enforce it; we dedupe by `id` in code)
// - every relationship is optional, with no `.deny` delete rules
// - media is `.externalStorage` Data, which syncs as CKAsset

@Model
final class Board {
    /// Stable config ID. Matches `HumBoard.id` in hum.json. Not unique-constrained (see above).
    var id: UUID = UUID()
    var name: String = ""
    var rows: Int = 3
    var columns: Int = 3
    var isHome: Bool = false
    /// The photo of a photo scene. Each tile's `area` says where it is in the photo.
    @Attribute(.externalStorage) var photoData: Data?
    /// A scene without the outlines and labels of its areas: only the photo. The areas still work.
    var hideOutlines: Bool = false
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    /// Unknown fields from imported files, kept so export gives them back.
    var extraJSON: Data?

    @Relationship(deleteRule: .cascade, inverse: \Tile.board)
    var tiles: [Tile]? = []

    init(id: UUID = UUID(), name: String, rows: Int, columns: Int, isHome: Bool = false) {
        self.id = id
        self.name = name
        self.rows = rows
        self.columns = columns
        self.isHome = isHome
    }

    /// True if the child sees this board as a photo to tap in. Home is always a grid, even if an older Hum
    /// (which doesn't know scenes) made a scene Home.
    var isScene: Bool { !isHome && photoData != nil }

    /// True if this scene has something to tap in its photo. Then its tiles without an area don't show.
    var showsOnlyAreas: Bool { isScene && placedTiles.contains { !$0.isHidden && $0.area != nil } }

    /// Tiles that have a spot on the grid.
    var placedTiles: [Tile] { (tiles ?? []).filter { $0.row != nil && $0.column != nil } }
    /// New tiles from an import, AI or sync conflict that are waiting for the parent to place them.
    var unplacedTiles: [Tile] { (tiles ?? []).filter { $0.row == nil || $0.column == nil } }
}

@Model
final class Tile {
    var id: UUID = UUID()
    /// Short text shown on the tile.
    var label: String = ""
    /// What the tile says: one whole gestalt. Never split into words.
    var spokenText: String = ""
    var functionRaw: String?
    var colorHex: String?
    /// A plain UUID instead of a relationship: no cycles, and a deleted board just makes the link inert.
    var linkedBoardID: UUID?
    var isHidden: Bool = false
    /// `nil` means unplaced. An unplaced tile is never shown to the child.
    var row: Int?
    var column: Int?
    /// Only changed by an explicit parent move. Used to settle sync conflicts deterministically.
    var positionUpdatedAt: Date = Date.now
    /// No longer used: iPhone once showed big boards as pages, and these held each tile's spot there.
    /// Kept so stores and iCloud records from earlier builds still open.
    var phonePage: Int?
    var phoneRow: Int?
    var phoneColumn: Int?
    /// Placeholder emoji until the parent adds a photo.
    var symbol: String?
    @Attribute(.externalStorage) var imageData: Data?
    /// Credit and licence of the picture, for symbols from a symbol set. Cleared when the picture changes.
    /// Optional, so SwiftData's lightweight migration and CloudKit both accept it.
    var imageCredit: String?
    @Attribute(.externalStorage) var audioData: Data?
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    /// The tile's `HumArea` on a photo scene, as JSON. One field, so sync never mixes two devices' areas,
    /// and a new kind of shape needs no new field.
    var areaJSON: Data?
    var extraJSON: Data?
    var board: Board?

    init(id: UUID = UUID(), label: String, spokenText: String, row: Int?, column: Int?) {
        self.id = id
        self.label = label
        self.spokenText = spokenText
        self.row = row
        self.column = column
    }

    var function: TileFunction? {
        get { functionRaw.flatMap(TileFunction.init(rawValue:)) }
        set { functionRaw = newValue?.rawValue }
    }

    /// Where the tile is in its scene's photo.
    var area: HumArea? {
        get { areaJSON.flatMap { try? JSONDecoder().decode(HumArea.self, from: $0) } }
        set {
            // Sorted, so the same area is always the same data.
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            areaJSON = newValue.flatMap { try? encoder.encode($0) }
        }
    }
}

enum HumSchema {
    static let models: [any PersistentModel.Type] = [Board.self, Tile.self]
}
