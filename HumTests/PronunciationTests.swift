// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import AVFAudio
import Foundation
import Testing
@testable import Hum

private func list(_ pairs: KeyValuePairs<String, String>) -> Pronunciation {
    Pronunciation(entries(pairs))
}

private func entries(_ pairs: KeyValuePairs<String, String>) -> [PronunciationEntry] {
    pairs.map { PronunciationEntry(word: $0.key, sayAs: $0.value) }
}

/// Which words in a phrase the pronunciation list changes, and which it leaves alone.
@Suite("Pronunciation list")
struct PronunciationTests {
    @Test(arguments: [
        ("Siobhan", "shih-vawn"),
        ("I love Siobhan!", "I love shih-vawn!"),
        ("SIOBHAN, siobhan", "shih-vawn, shih-vawn"),
        ("Siobhan's turn", "shih-vawn's turn"),
        ("Siobhan’s turn", "shih-vawn’s turn"),
        ("“Siobhan” (Siobhan) Siobhan-Marie", "“shih-vawn” (shih-vawn) shih-vawn-Marie"),
        ("Chez l'Siobhan", "Chez l'shih-vawn"),
        ("我喜欢Siobhan。", "我喜欢shih-vawn。"),
    ])
    func wholeWordsChange(text: String, spoken: String) {
        #expect(list(["Siobhan": "shih-vawn"]).spoken(for: text) == spoken)
    }

    @Test(arguments: ["", "Hello!", "Siobhans", "MySiobhan", "Siobhan2", "Siobhané"])
    func otherWordsStay(text: String) {
        #expect(list(["Siobhan": "shih-vawn"]).spoken(for: text) == nil)
    }

    @Test func aShortNameIsntFoundInsideAContraction() {
        let don = list(["Don": "dawn"])
        #expect(don.spoken(for: "Don't go") == nil)
        #expect(don.spoken(for: "Don’t go, Don") == "Don’t go, dawn")
        #expect(don.spoken(for: "Don'll come") == "dawn'll come")
    }

    @Test func theLongerEntryWinsWhateverTheOrder() {
        for names in [list(["Anna": "ah-na", "Anna Maria": "ana-mareeya"]), list(["Anna Maria": "ana-mareeya", "Anna": "ah-na"])] {
            #expect(names.spoken(for: "Anna Maria and Anna") == "ana-mareeya and ah-na")
        }
    }

    @Test func anEntryNeverChangesAnothersResult() {
        #expect(list(["Ann": "Bea", "Bea": "Ann"]).spoken(for: "Ann, Bea") == "Bea, Ann")
        #expect(list(["Leigh": "Leigh Leigh"]).spoken(for: "Leigh") == "Leigh Leigh")
    }

    @Test func symbolsInAnEntryAreOnlyText() {
        #expect(list(["C++": "see plus plus"]).spoken(for: "C++ (C)") == "see plus plus (C)")
        #expect(list(["Ann": #"$1 \0"#]).spoken(for: "Ann") == #"$1 \0"#)
        #expect(list(["(": "x", "Ann": "Bea"]).spoken(for: "Ann") == "Bea")
    }

    @Test func accentsAndApostrophesMatchHoweverTheyAreTyped() {
        #expect(list(["Zoe\u{308}": "zoh-ee"]).spoken(for: "Zo\u{EB}") == "zoh-ee")
        #expect(list(["Zo\u{EB}": "zoh-ee"]).spoken(for: "Zoe\u{308}!") == "zoh-ee!")
        #expect(list(["O'Brien": "oh-bryan"]).spoken(for: "Mr O’Brien") == "Mr oh-bryan")
        #expect(list(["Anna Maria": "x"]).spoken(for: "Anna  Maria") == "x")
    }

    /// Chinese, Japanese and Thai don't put spaces between words.
    @Test func languagesWithoutSpacesWork() {
        #expect(list(["重庆": "虫庆"]).spoken(for: "我在重庆玩") == "我在虫庆玩")
        #expect(list(["東海林": "しょうじ"]).spoken(for: "東海林さん") == "しょうじさん")
        #expect(list(["สมชาย": "สม-ชาย"]).spoken(for: "ฉันรักสมชายมาก") == "ฉันรักสม-ชายมาก")
    }

    @Test func unfinishedEntriesDoNothing() {
        #expect(list([:]).spoken(for: "Ann") == nil)
        #expect(list(["Ann": "  ", " ": "x"]).spoken(for: "Ann, hi") == nil)
    }

    @Test func theSameWordIsRecognized() {
        #expect(Pronunciation.isSameWord("Siobhan", " siobhan "))
        #expect(Pronunciation.isSameWord("O'Brien", "O’Brien"))
        #expect(!Pronunciation.isSameWord("Zoe", "Zoë"))
    }
}

/// The list in the app: only the voice changes, and each phrase is corrected once.
@MainActor
@Suite("Pronunciation in speech")
struct PronunciationSpeechTests {
    private func service(_ pairs: KeyValuePairs<String, String>) -> SpeechService {
        let speech = SpeechService(voice: .init(identifier: "a", rate: 0.5, pitch: 1, volume: 1))
        speech.update(pronunciations: entries(pairs))
        return speech
    }

    @Test func theVoiceReadsTheNewSpellingAndTheKeyKeepsTheWords() {
        let key = service(["Siobhan": "shih-vawn"]).key(for: "Hi Siobhan")
        #expect(key.text == "Hi Siobhan")
        #expect(SpeechRenderer.utterance(for: key, voice: nil).speechString == "Hi shih-vawn")
    }

    @Test func otherPhrasesKeepTheirSavedSpeech() {
        let plain = service([:]).key(for: "All done")
        let listed = service(["Siobhan": "shih-vawn"])
        #expect(listed.key(for: "All done") == plain)
        #expect(listed.key(for: "All done").fileName == plain.fileName)
        #expect(listed.key(for: "Siobhan").fileName != service([:]).key(for: "Siobhan").fileName)
    }

    /// "Leigh" → "Leigh Leigh" would grow each time the list was used on its own result.
    @Test func aVoiceChangeDoesntCorrectAPhraseTwice() {
        let speech = service(["Leigh": "Leigh Leigh"])
        speech.prepare(["Leigh"])
        #expect(speech.pendingRenders == 1)
        speech.update(voice: .init(identifier: "a", rate: 0.5, pitch: 1, volume: 0.5))
        #expect(speech.pendingRenders == 1, "Only the volume changed: the phrase waiting is still right")
        #expect(speech.key(for: "Leigh").spoken == "Leigh Leigh")
    }

    @Test func changingTheListDropsOnlyThePhrasesItTouches() {
        let speech = service([:])
        speech.prepare(["Hi Siobhan", "All done"])
        #expect(speech.pendingRenders == 2)
        speech.update(pronunciations: entries(["Siobhan": "shih-vawn"]))
        #expect(speech.pendingRenders == 1)
    }

    @Test func theListIsKeptOnTheDeviceAndUsedAtLaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "HumTests-\(UUID().uuidString)"))
        let saved = entries(["Siobhan": "shih-vawn"])
        DeviceSettings(defaults: defaults).pronunciations = saved
        let model = AppModel(container: Persistence.makeContainer(inMemory: true),
                             settings: DeviceSettings(defaults: defaults), history: SpeechHistory(fileURL: nil))
        #expect(model.settings.pronunciations == saved)
        #expect(model.speech.key(for: "Siobhan").spoken == "shih-vawn")
    }

    /// The tap path runs this for every tap, so it must stay far below one screen frame.
    @Test func aLongListIsQuick() {
        let names = Pronunciation((0..<200).map { PronunciationEntry(word: "Name\($0)", sayAs: "name \($0)") })
        let clock = ContinuousClock()
        let time = (0..<5).map { _ in clock.measure { _ = names.spoken(for: "Can we go and see Name150 at the park today?") } }.min()!
        print("Pronunciation, 200 words: \(time)")
        #expect(time < .milliseconds(5))
    }
}
