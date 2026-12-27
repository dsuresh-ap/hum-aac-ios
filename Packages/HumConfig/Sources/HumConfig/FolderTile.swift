// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What an import and the AI helper both need to put a new folder on a board.
extension HumBoard {
    /// The first spot that is free, going row by row from the top left. Nil when the board is full.
    func firstSpot(where isFree: (_ row: Int, _ column: Int) -> Bool) -> (row: Int, column: Int)? {
        for r in 0..<rows {
            for c in 0..<columns where isFree(r, c) { return (r, c) }
        }
        return nil
    }

    /// A new, silent tile that opens this board, with an emoji guessed from its name.
    func folderTile(row: Int, column: Int) -> HumTile {
        HumTile(label: name, spokenText: "", row: row, column: column, linkedBoardID: id,
                symbol: EmojiSuggester.suggestion(label: name, spokenText: "") ?? "📁")
    }
}
