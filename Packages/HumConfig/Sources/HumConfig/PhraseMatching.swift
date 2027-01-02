// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Compares words and phrases, forgiving capitals, punctuation and curly quotes.
public enum PhraseMatching {
    /// Lowercases, folds curly quotes and strips punctuation so phrase matching is forgiving.
    public static func normalize(_ text: String) -> String {
        let folded = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        let kept = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) || scalar == "'"
                ? Character(scalar) : " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// True if `text` is a smaller piece of `phrase` (a run of its words, but not the whole thing).
    /// Used to catch AI output that changed what the user wrote by splitting it into several tiles.
    public static func isPiece(_ text: String, of phrase: String) -> Bool {
        let part = normalize(text).split(separator: " ")
        let whole = normalize(phrase).split(separator: " ")
        guard !part.isEmpty, part.count < whole.count else { return false }
        for start in 0...(whole.count - part.count) where Array(whole[start..<(start + part.count)]) == part {
            return true
        }
        return false
    }
}
