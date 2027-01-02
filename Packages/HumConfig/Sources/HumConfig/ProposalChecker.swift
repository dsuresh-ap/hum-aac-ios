// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A tile suggested by the AI helper, before any checks.
public struct ProposedTile: Sendable, Equatable {
    public var label: String
    public var spokenText: String
    public var function: TileFunction?
    /// A sub-board name the model suggests (nil = the board being edited).
    public var boardName: String?
    /// Placeholder emoji until the user adds a photo. Filled in from the words when nil.
    public var symbol: String?

    public init(label: String, spokenText: String, function: TileFunction? = nil, boardName: String? = nil, symbol: String? = nil) {
        self.label = label
        self.spokenText = spokenText
        self.function = function
        self.boardName = boardName
        self.symbol = symbol
    }
}

public struct ProposalCheckResult: Sendable, Equatable {
    public var tiles: [ProposedTile]
    /// Notes for the user about what the checks changed.
    public var notes: [ProposalNote]
}

/// What the checks changed, for the user. The app shows these in its own language; `text` is the
/// English version (for the command-line tool and tests).
public enum ProposalNote: Sendable, Hashable {
    /// The model split words the user wrote, so the user's own version is used.
    case keptAsWritten(phrase: String)
    /// The phrase is already on the boards.
    case alreadyOnBoards(phrase: String)

    public var text: String {
        switch self {
        case .keptAsWritten(let phrase): return "Kept “\(phrase)” as you wrote it."
        case .alreadyOnBoards(let phrase): return "“\(phrase)” is already on your boards."
        }
    }
}

/// Tidies suggested tiles: AI output and pasted lines both pass through here, then the user picks what to
/// add. Words, phrases and sentences are all fine, and nothing is left out because of what it says.
public enum ProposalChecker {
    public static let maxLabelWords = 4

    /// `userPhrases` is what the user wrote themselves (pasted lines, or words in quotes). Those are kept
    /// exactly, and are offered even when a board already has them.
    public static func check(_ proposal: [ProposedTile], userPhrases: [String], existing: HumDocument) -> ProposalCheckResult {
        var notes: [ProposalNote] = []
        var tiles: [ProposedTile] = []
        let phrases = userPhrases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let written = Set(phrases.map(PhraseMatching.normalize))
        let suggested = Set(proposal.map { PhraseMatching.normalize($0.spokenText) })
        // Phrases the user wrote that the model didn't give back. A piece of one is a split, not a new idea.
        let missing = phrases.filter { !suggested.contains(PhraseMatching.normalize($0)) }

        for var tile in proposal {
            tile.spokenText = String(tile.spokenText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
            tile.label = String(tile.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            if tile.spokenText.isEmpty { continue }

            // 1. The user's own words stay as they wrote them.
            if !written.contains(PhraseMatching.normalize(tile.spokenText)),
               let whole = missing.first(where: { PhraseMatching.isPiece(tile.spokenText, of: $0) }) {
                if !notes.contains(.keptAsWritten(phrase: whole)) { notes.append(.keptAsWritten(phrase: whole)) }
                tile.spokenText = whole
                tile.label = shortLabel(for: whole)
            }
            // 2. Short labels.
            if tile.label.isEmpty || tile.label.split(separator: " ").count > maxLabelWords {
                tile.label = shortLabel(for: tile.spokenText)
            }
            // 3. One real emoji as the placeholder picture, or a guess from the words.
            if let symbol = tile.symbol, !EmojiSuggester.isSingleEmoji(symbol) { tile.symbol = nil }
            if tile.symbol == nil { tile.symbol = EmojiSuggester.suggestion(label: tile.label, spokenText: tile.spokenText) }
            tiles.append(tile)
        }

        // 4. No repeats. The model's own ideas are left out when a board already has them; what the user
        // wrote is still offered (the same words can be useful on several boards), with a note.
        let onBoards = Set(existing.boards.flatMap { $0.tiles.map { PhraseMatching.normalize($0.spokenText) } })
        var seen: Set<String> = []
        var unique: [ProposedTile] = []
        for tile in tiles {
            let key = PhraseMatching.normalize(tile.spokenText)
            // Only symbols or emoji ("👍"): nothing to compare, so compare the text itself.
            guard seen.insert(key.isEmpty ? tile.spokenText : key).inserted else { continue }
            let isOnBoards = !key.isEmpty && onBoards.contains(key)
            if isOnBoards { notes.append(.alreadyOnBoards(phrase: tile.spokenText)) }
            if !isOnBoards || written.contains(key) { unique.append(tile) }
        }

        return ProposalCheckResult(tiles: unique, notes: notes)
    }

    /// Builds a document holding only the new tiles, placed in free spots, for the normal import preview.
    /// Tiles go on the board being edited. A tile can go elsewhere only when the model named a folder:
    /// - a folder that a tile on the board being edited already opens;
    /// - a new folder, which gets a folder tile on the board being edited, so it can be reached.
    /// Any other board name is ignored. Existing tiles are never included, so nothing can move or be removed.
    public static func document(from tiles: [ProposedTile], targetBoardID: UUID?, existing: HumDocument) -> HumDocument {
        var boards: [UUID: HumBoard] = [:]
        var order: [UUID] = []
        var occupied: [UUID: Set<String>] = [:]
        var overflow: [UUID: Int] = [:]
        for board in existing.boards {
            occupied[board.id] = Set(board.tiles.map { "\($0.row),\($0.column)" })
        }
        let fallback = existing.boards.first { $0.id == targetBoardID } ?? existing.homeBoard ?? existing.boards.first
        let reachable = Set(fallback?.tiles.compactMap(\.linkedBoardID) ?? [])
        /// The IDs of new folders, by lowercased name.
        var newFolders: [String: UUID] = [:]

        func copy(of board: HumBoard) -> HumBoard {
            boards[board.id] ?? HumBoard(id: board.id, name: board.name, rows: board.rows, columns: board.columns, isHome: board.isHome)
        }

        func boardFor(_ tile: ProposedTile) -> HumBoard {
            let name = tile.boardName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sameName = { (other: String) in other.localizedCaseInsensitiveCompare(name) == .orderedSame }
            if !name.isEmpty, let fallback, !sameName(fallback.name) {
                if let match = existing.boards.first(where: { sameName($0.name) }) {
                    if reachable.contains(match.id) { return copy(of: match) }
                    return copy(of: fallback)  // a board that can't be reached from here: stay on this one
                }
                if let made = newFolders[name.lowercased()], let board = boards[made] { return board }
                let folder = HumBoard(name: name, rows: 3, columns: 4)
                newFolders[name.lowercased()] = folder.id
                return folder
            }
            if let fallback { return copy(of: fallback) }
            return boards.values.first { $0.isHome } ?? HumBoard(name: "Home", rows: 3, columns: 4, isHome: true)
        }

        func place(_ tile: HumTile, on board: inout HumBoard) {
            var taken = occupied[board.id] ?? []
            let spot = board.firstSpot { !taken.contains("\($0),\($1)") }
            // Full board: point at a distinct taken spot. The merge planner then puts the tile in the
            // "needs a spot" tray, and the document itself stays valid (no two new tiles share a spot).
            let overflowIndex = overflow[board.id, default: 0]
            let (row, column) = spot ?? ((overflowIndex / board.columns) % board.rows, overflowIndex % board.columns)
            if spot != nil { taken.insert("\(row),\(column)") } else { overflow[board.id] = overflowIndex + 1 }
            occupied[board.id] = taken
            var placed = tile
            placed.row = row
            placed.column = column
            board.tiles.append(placed)
            if boards[board.id] == nil { order.append(board.id) }
            boards[board.id] = board
        }

        for proposed in tiles {
            var board = boardFor(proposed)
            let isNewFolder = newFolders.values.contains(board.id) && boards[board.id] == nil
            if isNewFolder, var host = fallback.map(copy(of:)) {
                // The tile that opens the new folder goes on the board being edited, before the folder's tiles.
                place(board.folderTile(row: 0, column: 0), on: &host)
            }
            place(HumTile(label: proposed.label, spokenText: proposed.spokenText, row: 0, column: 0,
                          function: proposed.function, symbol: proposed.symbol), on: &board)
        }
        return HumDocument(boards: order.compactMap { boards[$0] })
    }

    /// "Paste phrases" without AI: each line becomes one tile, exactly as written. Blank lines are skipped.
    public static func tiles(fromLines text: String) -> [ProposedTile] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { ProposedTile(label: shortLabel(for: $0), spokenText: $0) }
    }

    /// Small words a label shouldn't end on ("Let's go to the" reads like a mistake).
    static let trailingWords: Set<String> = [
        "a", "an", "the", "to", "of", "and", "or", "in", "on", "at", "for", "with", "from", "my", "your", "our",
        "is", "are", "some", "this", "that",
    ]

    /// First few words, without trailing punctuation or a dangling small word:
    /// "Let's go to the park!" → "Let's go to the" → "Let's go".
    public static func shortLabel(for phrase: String) -> String {
        let punctuation = CharacterSet(charactersIn: "!?.,;:\u{201C}\u{201D}\" ")
        var words = phrase.split(separator: " ").prefix(maxLabelWords).map(String.init)
        let cut = phrase.split(separator: " ").count > words.count
        while cut, words.count > 1,
              trailingWords.contains(words.last!.lowercased().trimmingCharacters(in: punctuation)) {
            words.removeLast()
        }
        return words.joined(separator: " ").trimmingCharacters(in: punctuation)
    }
}
