// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoreGraphics
import HumConfig

/// What the child grid draws: a frozen copy of one board.
///
/// Child mode renders from this snapshot, never straight from SwiftData. Incoming changes (sync,
/// imports, App Intents) can then wait until the child is not mid-tap, and a slow fetch never
/// delays a tap.
struct BoardSnapshot: Equatable {
    struct Cell: Equatable, Identifiable {
        var id: UUID
        var label: String
        var spokenText: String
        var function: TileFunction?
        var colorHex: String?
        var symbol: String?
        var image: CGImage?
        var linkedBoardID: UUID?
        var linkedBoardExists: Bool
        /// Key of the decoded recording, if the parent recorded this phrase. Changes when re-recorded.
        var recordingKey: String?
        /// Where the tile is in the photo. Set only on a photo scene.
        var area: HumArea?

        static func == (a: Cell, b: Cell) -> Bool {
            a.id == b.id && a.label == b.label && a.spokenText == b.spokenText && a.function == b.function
                && a.colorHex == b.colorHex && a.symbol == b.symbol && a.image === b.image
                && a.linkedBoardID == b.linkedBoardID && a.linkedBoardExists == b.linkedBoardExists
                && a.recordingKey == b.recordingKey && a.area == b.area
        }
    }

    /// The photo of a photo scene.
    struct Scene: Equatable {
        var photo: CGImage
        var showsOutlines: Bool

        static func == (a: Scene, b: Scene) -> Bool { a.photo === b.photo && a.showsOutlines == b.showsOutlines }
    }

    var boardID: UUID
    var name: String
    var rows: Int
    var columns: Int
    var isHome: Bool
    /// `cells[row][column]`: nil is an empty or hidden slot. Hidden tiles keep their slot.
    var cells: [[Cell?]]
    /// Set when the child sees a photo to tap in, not a grid. Then every cell has an `area`.
    var scene: Scene?
}
