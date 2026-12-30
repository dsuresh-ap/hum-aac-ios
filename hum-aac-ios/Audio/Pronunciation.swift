// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One line of the parent's pronunciation list: when a phrase has `word`, the voice says `sayAs`.
nonisolated struct PronunciationEntry: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    /// As it's written on tiles, for example "Siobhan". May be more than one word.
    var word = ""
    /// As the voice should read it, for example "shih-vawn".
    var sayAs = ""
}

/// The pronunciation list, ready to use on a phrase. It changes only what the voice reads: the screen,
/// the history and the sentence strip keep the parent's words.
///
/// All words are looked for in one pass, so one entry never changes what another entry put in.
nonisolated struct Pronunciation: Sendable {
    let entries: [PronunciationEntry]
    /// One group per entry in `replacements`. Nil when the list is empty.
    private let pattern: NSRegularExpression?
    private let replacements: [String]

    init(_ entries: [PronunciationEntry] = []) {
        self.entries = entries
        // The longest first, so "Anna Maria" wins over "Anna".
        let usable = entries
            .map { (word: Self.clean($0.word), sayAs: Self.clean($0.sayAs)) }
            .filter { !$0.word.isEmpty && !$0.sayAs.isEmpty }
            .sorted { $0.word.count > $1.word.count }
        replacements = usable.map(\.sayAs)
        pattern = usable.isEmpty ? nil : try? NSRegularExpression(
            pattern: usable.map { "(\(Self.pattern(for: $0.word)))" }.joined(separator: "|"),
            options: .caseInsensitive)
    }

    /// What the voice should read for `text`, or nil when the list doesn't change it.
    func spoken(for text: String) -> String? {
        guard let pattern else { return nil }
        // "é" can be stored in two ways; make both the same before comparing.
        let source = text.precomposedStringWithCanonicalMapping as NSString
        var result = ""
        var end = 0
        for match in pattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
            guard let entry = replacements.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }) else { continue }
            result += source.substring(with: NSRange(location: end, length: match.range.location - end))
            result += replacements[entry]
            end = NSMaxRange(match.range)
        }
        guard end > 0 else { return nil }
        return result + source.substring(from: end)
    }

    /// Whether two entries are for the same word, so the list keeps only one of them.
    static func isSameWord(_ a: String, _ b: String) -> Bool {
        func plain(_ word: String) -> String {
            clean(word).replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return plain(a).compare(plain(b), options: .caseInsensitive) == .orderedSame
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    /// Letters of languages that don't put spaces between words. There is no word edge to look for there.
    private static let unspaced = #"\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}"#
    /// Letters, accents and digits of the other languages: next to one of these, it's a longer word.
    private static let wordPart = "[[\\p{L}\\p{M}\\p{N}]-[\(unspaced)]]"

    private static func pattern(for word: String) -> String {
        let body = word.split(whereSeparator: \.isWhitespace).map { part in
            // Keyboards type either apostrophe.
            part.split(omittingEmptySubsequences: false) { $0 == "'" || $0 == "’" }
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
                .joined(separator: "['’]")
        }.joined(separator: #"\s+"#)
        let before = startsOrEndsUnspaced(word.first) ? "" : "(?<!\(wordPart))"
        // "Siobhan's" is still Siobhan, but "Don't" isn't Don.
        let after = startsOrEndsUnspaced(word.last) ? #"(?!\p{M})"# : "(?!\(wordPart)|['’]t(?!\(wordPart)))"
        return before + body + after
    }

    private static func startsOrEndsUnspaced(_ character: Character?) -> Bool {
        character.map { String($0).range(of: "[\(unspaced)]", options: .regularExpression) != nil } ?? false
    }
}
