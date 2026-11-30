// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// English text → the phonemes Kokoro reads, from misaki's lexicon (Apache-2.0), with no espeak.
///
/// A small port of misaki's lexicon rules (hexgrad/misaki, `en.py`): gold entries before silver ones,
/// extra stress on capitalized words, the words whose sound depends on the next word ("a", "the",
/// "to", "in"), and -s, -ed and -ing endings. misaki also tags parts of speech and falls back to
/// espeak (GPL) for unknown words; we do neither. Words misaki lacks ("broccoli", many names) come
/// from the CMU Pronouncing Dictionary (BSD-2-Clause) when it's bundled. A word in neither
/// ("Glinda") is guessed from its spelling by `KokoroG2P` when that's bundled, else spelled out.
nonisolated final class KokoroPhonemizer: Sendable {
    let british: Bool
    private let gold: [String: String]
    private let silver: [String: String]
    /// CMUdict words misaki lacks (`kokoro-lexicon-us_cmu.json`), American; used for both accents.
    private let extra: [String: String]
    /// Stressed forms some words take at the end of a phrase ("Yes I can."), misaki's "None" tag.
    private let atEnd: [String: String]
    /// Guesses words no lexicon has. Nil when it isn't bundled: those words are spelled out.
    private let guesser: KokoroG2P?
    /// Whether words no lexicon has are guessed (true) or spelled out.
    var canGuess: Bool { guesser != nil }

    /// Loads `kokoro-lexicon-{us|gb}_{gold|silver}.json` from `bundle`. Nil when they're not bundled.
    convenience init?(bundle: Bundle = .main, british: Bool) {
        self.init(resources: { bundle.url(forResource: $0, withExtension: $1) }, british: british)
    }

    /// Loads the lexicons through `resources` (name, extension → file).
    convenience init?(resources: (String, String) -> URL?, british: Bool) {
        let region = british ? "gb" : "us"
        guard let goldURL = resources("kokoro-lexicon-\(region)_gold", "json"),
              let silverURL = resources("kokoro-lexicon-\(region)_silver", "json"),
              let gold = try? JSONSerialization.jsonObject(with: Data(contentsOf: goldURL)) as? [String: Any],
              let silver = try? JSONSerialization.jsonObject(with: Data(contentsOf: silverURL)) as? [String: Any]
        else { return nil }
        let extra = resources("kokoro-lexicon-us_cmu", "json")
            .flatMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] } ?? [:]
        self.init(gold: gold, silver: silver, extra: extra, guesser: KokoroG2P(resources: resources), british: british)
    }

    /// `gold` and `silver` map a word to its phonemes, or to phonemes per part of speech
    /// (`{"DEFAULT": …, "VBD": …}`). We have no part-of-speech tags, so we keep DEFAULT, except for
    /// the few `preferredTag` words.
    init(gold: [String: Any], silver: [String: Any], extra: [String: Any] = [:], guesser: KokoroG2P? = nil, british: Bool) {
        self.british = british
        self.guesser = guesser
        self.gold = Self.grow(gold, tag: nil)
        self.silver = Self.grow(silver, tag: nil)
        self.extra = Self.grow(extra, tag: nil)
        self.atEnd = Self.grow(gold, tag: "None").merging(Self.grow(silver, tag: "None")) { g, _ in g }
    }

    /// AAC mostly says "that" as a demonstrative ("I want that"), which misaki tags DT.
    private static let preferredTag = ["that": "DT"]

    /// Adds "Word" for "word" and "word" for "Word", like misaki's `grow_dictionary`. With `tag`, keeps
    /// only the entries that have that tag.
    private static func grow(_ raw: [String: Any], tag: String?) -> [String: String] {
        var plain: [String: String] = [:]
        plain.reserveCapacity(tag == nil ? raw.count * 2 : 64)
        for (word, value) in raw {
            if let tag {
                if let d = value as? [String: Any], let s = d[tag] as? String { plain[word] = s }
            } else if let s = value as? String {
                plain[word] = s
            } else if let d = value as? [String: Any],
                      let s = (preferredTag[word.lowercased()].flatMap { d[$0] } ?? d["DEFAULT"]) as? String {
                plain[word] = s
            }
        }
        var grown = plain
        for (word, ps) in plain where word.count >= 2 {
            let lower = word.lowercased(), capital = capitalized(word)
            if word == lower, word != capital { if plain[capital] == nil { grown[capital] = ps } }
            else if word == capitalized(lower) { if plain[lower] == nil { grown[lower] = ps } }
        }
        return grown
    }

    // MARK: Text → phonemes

    private struct Token { var text: String; var isWord: Bool; var spaceAfter: Bool }

    /// Phonemes for a whole phrase, words separated by spaces, punctuation kept.
    func phonemes(for text: String) -> String {
        let tokens = splitHyphens(Self.tokenize(Self.spellNumbers(text)))
        var out = [String](repeating: "", count: tokens.count)
        var futureVowel: Bool?  // does the next word start with a vowel sound? nil: no next word
        for i in tokens.indices.reversed() {
            let token = tokens[i]
            let ps = token.isWord ? (word(token.text, futureVowel: futureVowel) ?? "") : token.text
            out[i] = ps
            if let first = ps.unicodeScalars.first(where: { Self.vowels.contains($0) || Self.consonants.contains($0) || Self.pauses.contains($0) }) {
                futureVowel = Self.pauses.contains(first) ? nil : Self.vowels.contains(first)
            }
        }
        var result = ""
        for (i, token) in tokens.enumerated() where !out[i].isEmpty {
            result += out[i]
            if token.spaceAfter { result += " " }
        }
        // Kokoro v1.0 writes the flap as T and the glottal stop as t.
        return result.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "ɾ", with: "T").replacingOccurrences(of: "ʔ", with: "t")
    }

    /// Whole numbers become words ("3" → "three").
    private static func spellNumbers(_ text: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: "en_US")
        var result = "", digits = ""
        func flush() {
            if !digits.isEmpty, let n = Int(digits), let words = formatter.string(from: NSNumber(value: n)) { result += words }
            digits = ""
        }
        for c in text {
            if c.isASCII, c.isNumber { digits.append(c) } else { flush(); result.append(c) }
        }
        flush()
        return result
    }

    /// Keeps a hyphenated word the lexicon knows ("uh-oh" → ˈʌˌO, as misaki does); splits the rest
    /// into words ("ice-cream" → "ice cream").
    private func splitHyphens(_ tokens: [Token]) -> [Token] {
        tokens.flatMap { token -> [Token] in
            guard token.isWord, token.text.contains("-") else { return [token] }
            let word = token.text.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if gold[word] != nil || silver[word] != nil || gold[word.lowercased()] != nil || silver[word.lowercased()] != nil {
                return [Token(text: word, isWord: true, spaceAfter: token.spaceAfter)]
            }
            let parts = word.split(separator: "-").map(String.init)
            return parts.enumerated().map { i, part in
                Token(text: part, isWord: true, spaceAfter: i < parts.count - 1 || token.spaceAfter)
            }
        }
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        func endWord() {
            if !word.isEmpty { tokens.append(Token(text: word, isWord: true, spaceAfter: false)); word = "" }
        }
        for c in text {
            let c: Character = (c == "’" || c == "‘") ? "'" : c
            if c.isLetter || ((c == "'" || c == "-") && !word.isEmpty) {
                word.append(c)
            } else if c.isWhitespace || c == "/" {
                endWord()
                if !tokens.isEmpty { tokens[tokens.count - 1].spaceAfter = true }
            } else if c.unicodeScalars.count == 1, punctuation.contains(c.unicodeScalars.first!) {
                endWord()
                tokens.append(Token(text: String(c), isWord: false, spaceAfter: false))
            } else {
                endWord()  // other symbols are dropped
            }
        }
        endWord()
        return tokens
    }

    /// Words in `text` that no lexicon has, so they're guessed (or spelled out without the guesser).
    /// For the voice-lab report; all-capital words like "TV" are meant to be spelled and aren't listed.
    func unknownWords(in text: String) -> [String] {
        splitHyphens(Self.tokenize(Self.spellNumbers(text))).filter(\.isWord).map(\.text).filter { w in
            w.count > 1 && w != w.uppercased() && fromLexicon(w, futureVowel: false) == nil
        }
    }

    // MARK: One word

    func word(_ word: String, futureVowel: Bool?) -> String? {
        if let ps = fromLexicon(word, futureVowel: futureVowel) { return ps }
        // misaki asks espeak here. A stretched name ("Glindaaa") is guessed with one letter ("Glinda").
        let unknown = Self.unstretched(word)?.1 ?? word
        if unknown.count > 1, let ps = guesser?.guess(unknown, british: british) {
            return Self.applyStress(ps, word == word.lowercased() ? nil : 0.5)
        }
        return spell(unknown)
    }

    /// The word from the lexicons and misaki's rules, or nil if none has it.
    private func fromLexicon(_ word: String, futureVowel: Bool?) -> String? {
        if let ps = lexiconWord(word, futureVowel: futureVowel) { return ps }
        // Stretched words ("Wheee", "Nooo", "Yesss"): try the letter twice ("whee"), then once ("no").
        if let (twice, once) = Self.unstretched(word) {
            for form in [twice, once] {
                if let ps = lexiconWord(form, futureVowel: futureVowel), ps != spell(form) { return ps }
            }
        }
        return nil
    }

    private func lexiconWord(_ word: String, futureVowel: Bool?) -> String? {
        if let special = specialCase(word, futureVowel: futureVowel) { return special }
        let end = futureVowel == nil
        let stress: Double? = word == word.lowercased() ? nil : (word == word.uppercased() && word.count > 1 ? 2 : 0.5)
        var word = word
        let lower = word.lowercased()
        if word.count > 1, word.replacingOccurrences(of: "'", with: "").allSatisfy(\.isLetter), word != lower,
           gold[word] == nil, silver[word] == nil,
           word == word.uppercased() || word.dropFirst() == word.dropFirst().lowercased(),
           gold[lower] != nil || silver[lower] != nil
            || stemS(lower, stress, end) != nil || stemED(lower, stress, end) != nil || stemING(lower, stress, end) != nil {
            word = lower
        }
        if isKnown(word) { return lookup(word, stress, end) }
        if word.hasSuffix("s'"), isKnown(String(word.dropLast(2)) + "'s") { return lookup(String(word.dropLast(2)) + "'s", stress, end) }
        if word.hasSuffix("'"), isKnown(String(word.dropLast())) { return lookup(String(word.dropLast()), stress, end) }
        if let s = stemS(word, stress, end) { return s }
        if let s = stemED(word, stress, end) { return s }
        if let s = stemING(word, stress ?? 0.5, end) { return s }
        // Last resort before spelling: CMUdict, after misaki's own rules (so "wanted" keeps misaki's -ed).
        if let ps = extra[word] ?? extra[word.lowercased()] { return Self.applyStress(ps, stress) }
        return nil
    }

    /// For a word with a letter 3+ times in a row, the word with that run cut to two letters and to
    /// one. Nil when there is no such run.
    private static func unstretched(_ word: String) -> (String, String)? {
        let c = Array(word)
        var i = 0
        while i < c.count {
            var j = i
            while j + 1 < c.count, c[j + 1].lowercased() == c[i].lowercased() { j += 1 }
            if j - i >= 2 {
                return (String(c[..<(i + 2)] + c[(j + 1)...]), String(c[..<(i + 1)] + c[(j + 1)...]))
            }
            i = j + 1
        }
        return nil
    }

    private func specialCase(_ word: String, futureVowel: Bool?) -> String? {
        switch word {
        case "a", "A": return "ɐ"
        case "an", "An", "AN": return "ɐn"
        case "am", "Am", "AM": return futureVowel == nil || word != "am" ? gold["am"] : "ɐm"
        case "I": return "ˌI"
        case "to", "To", "TO":
            guard let futureVowel else { return gold["to"] }
            return futureVowel ? "tʊ" : "tə"
        case "in", "In", "IN": return (futureVowel == nil ? "ˈ" : "") + "ɪn"
        case "the", "The", "THE": return futureVowel == true ? "ði" : "ðə"
        default: return nil
        }
    }

    private func isKnown(_ word: String) -> Bool {
        if gold[word] != nil || silver[word] != nil { return true }
        guard word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'" || $0 == "-") }) else { return false }
        if word.count == 1 { return true }
        if word == word.uppercased(), gold[word.lowercased()] != nil { return true }
        return word.dropFirst() == word.dropFirst().uppercased()
    }

    private func lookup(_ word: String, _ stress: Double?, _ end: Bool) -> String? {
        var word = word
        if word == word.uppercased(), gold[word] == nil { word = word.lowercased() }
        guard let ps = (end ? atEnd[word] : nil) ?? gold[word] ?? silver[word] else { return spell(word) }
        return Self.applyStress(ps, stress)
    }

    /// Letter by letter ("DVD", or a name that isn't in the lexicon).
    private func spell(_ word: String) -> String? {
        let letters = word.filter(\.isLetter)
        guard !letters.isEmpty else { return nil }
        var ps = ""
        for c in letters {
            guard let p = gold[String(c).uppercased()] else { return nil }
            ps += p
        }
        ps = Self.applyStress(ps, 0)
        guard let last = ps.range(of: "ˌ", options: .backwards) else { return ps }
        return ps.replacingCharacters(in: last, with: "ˈ")
    }

    private func stemS(_ word: String, _ stress: Double?, _ end: Bool) -> String? {
        guard word.count >= 3, word.hasSuffix("s") else { return nil }
        let stem: String
        if !word.hasSuffix("ss"), isKnown(String(word.dropLast())) { stem = String(word.dropLast()) }
        else if (word.hasSuffix("'s") || (word.count > 4 && word.hasSuffix("es") && !word.hasSuffix("ies"))),
                isKnown(String(word.dropLast(2))) { stem = String(word.dropLast(2)) }
        else if word.count > 4, word.hasSuffix("ies"), isKnown(String(word.dropLast(3)) + "y") { stem = String(word.dropLast(3)) + "y" }
        else { return nil }
        guard let ps = lookup(stem, stress, end), let last = ps.unicodeScalars.last else { return nil }
        if "ptkfθ".unicodeScalars.contains(last) { return ps + "s" }
        if "szʃʒʧʤ".unicodeScalars.contains(last) { return ps + (british ? "ɪ" : "ᵻ") + "z" }
        return ps + "z"
    }

    private func stemED(_ word: String, _ stress: Double?, _ end: Bool) -> String? {
        guard word.count >= 4, word.hasSuffix("d") else { return nil }
        let stem: String
        if !word.hasSuffix("dd"), isKnown(String(word.dropLast())) { stem = String(word.dropLast()) }
        else if word.count > 4, word.hasSuffix("ed"), !word.hasSuffix("eed"), isKnown(String(word.dropLast(2))) { stem = String(word.dropLast(2)) }
        else { return nil }
        guard let ps = lookup(stem, stress, end) else { return nil }
        let s = Array(ps.unicodeScalars)
        guard let last = s.last else { return nil }
        if "pkfθʃsʧ".unicodeScalars.contains(last) { return ps + "t" }
        if last == "d" { return ps + (british ? "ɪ" : "ᵻ") + "d" }
        if last != "t" { return ps + "d" }
        if british || s.count < 2 { return ps + "ɪd" }
        if Self.taus.contains(s[s.count - 2]) { return String(String.UnicodeScalarView(s.dropLast())) + "ɾᵻd" }
        return ps + "ᵻd"
    }

    private func stemING(_ word: String, _ stress: Double?, _ end: Bool) -> String? {
        guard word.count >= 5, word.hasSuffix("ing") else { return nil }
        let base = String(word.dropLast(3))
        let stem: String
        if word.count > 5, isKnown(base) { stem = base }
        else if isKnown(base + "e") { stem = base + "e" }
        else if word.count > 5, Self.doubledBeforeIng(word), isKnown(String(word.dropLast(4))) { stem = String(word.dropLast(4)) }
        else { return nil }
        guard let ps = lookup(stem, stress, end) else { return nil }
        let s = Array(ps.unicodeScalars)
        guard let last = s.last else { return nil }
        if british { return "əː".unicodeScalars.contains(last) ? nil : ps + "ɪŋ" }
        if s.count > 1, last == "t", Self.taus.contains(s[s.count - 2]) { return String(String.UnicodeScalarView(s.dropLast())) + "ɾɪŋ" }
        return ps + "ɪŋ"
    }

    /// misaki's `([bcdgklmnprstvxz])\1ing$|cking$`.
    private static func doubledBeforeIng(_ word: String) -> Bool {
        if word.hasSuffix("cking") { return true }
        let c = Array(word.dropLast(3))
        guard c.count >= 2, let last = c.last else { return false }
        return c[c.count - 2] == last && "bcdgklmnprstvxz".contains(last)
    }

    // MARK: Stress

    /// misaki's `apply_stress`: nil keeps the word as written; lower values remove stress, higher add it.
    static func applyStress(_ ps: String, _ stress: Double?) -> String {
        guard let stress else { return ps }
        let hasPrimary = ps.contains("ˈ"), hasSecondary = ps.contains("ˌ")
        func addBeforeFirstVowel(_ mark: Character) -> String {
            guard let i = ps.unicodeScalars.firstIndex(where: { vowels.contains($0) }) else { return ps }
            var s = ps.unicodeScalars
            s.insert(mark.unicodeScalars.first!, at: i)
            return String(s)
        }
        if stress < -1 { return ps.replacingOccurrences(of: "ˈ", with: "").replacingOccurrences(of: "ˌ", with: "") }
        if stress == -1 || ((stress == 0 || stress == -0.5) && hasPrimary) {
            return ps.replacingOccurrences(of: "ˌ", with: "").replacingOccurrences(of: "ˈ", with: "ˌ")
        }
        if [0, 0.5, 1].contains(stress), !hasPrimary, !hasSecondary { return addBeforeFirstVowel("ˌ") }
        if stress >= 1, !hasPrimary, hasSecondary { return ps.replacingOccurrences(of: "ˌ", with: "ˈ") }
        if stress > 1, !hasPrimary, !hasSecondary { return addBeforeFirstVowel("ˈ") }
        return ps
    }

    private static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst().lowercased() }

    private static let vowels = Set("AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ".unicodeScalars)
    private static let consonants = Set("bdfhjklmnpstvwzðŋɡɹɾʃʒʤʧθ".unicodeScalars)
    private static let taus = Set("AIOWYiuæɑəɛɪɹʊʌ".unicodeScalars)
    /// Punctuation that ends a word's context (misaki's NON_QUOTE_PUNCTS).
    private static let pauses = Set(";:,.!?—…".unicodeScalars)
    /// Punctuation Kokoro has tokens for.
    private static let punctuation = Set(";:,.!?—…\"()“”".unicodeScalars)
}
