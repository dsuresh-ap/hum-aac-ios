// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import Hum

/// Kokoro voices are only in developer builds (tools/voice-lab/coreml/export_app_bundle.py), so these
/// tests run only when the model is bundled.
@Suite("Kokoro voices", .enabled(if: !KokoroVoices.all.isEmpty, "Kokoro model not bundled in this build"))
struct KokoroTests {
    @Test func phonemesMatchMisaki() throws {
        // Expected strings are misaki 0.9.4's output for the same text.
        let p = try #require(KokoroPhonemizer(british: false))
        #expect(p.phonemes(for: "No thank you.") == "nˈO θˈæŋk ju.")
        #expect(p.phonemes(for: "To infinity and beyond!") == "tʊ ɪnfˈɪnəTi ænd bijˈɑnd!")
        #expect(p.phonemes(for: "Let's go to the park and see the ducks.") == "lˈɛts ɡˌO tə ðə pˈɑɹk ænd sˈi ðə dˈʌks.")
        #expect(p.phonemes(for: "What's that?") == "wˌʌts ðˈæt?")
        #expect(p.phonemes(for: "I have 3 cars.") == p.phonemes(for: "I have three cars."))
        #expect(p.phonemes(for: "I wanted the red one.") == "ˌI wˈɑntᵻd ðə ɹˈɛd wˈʌn.")
    }

    @Test func wordsMisakiLacksAreSaidNotSpelled() throws {
        let p = try #require(KokoroPhonemizer(british: false))
        #expect(p.phonemes(for: "broccoli") == "bɹˈɑkəli", "from CMUdict, not B-R-O-C-C-O-L-I")
        #expect(p.phonemes(for: "Wheee!") == "wˈi!")
        #expect(p.phonemes(for: "Nooo") == p.phonemes(for: "No"))
        #expect(p.unknownWords(in: "broccoli and chicken nuggets").isEmpty)
        #expect(p.unknownWords(in: "Zarnok wants juice") == ["Zarnok"])    }

    /// Names no lexicon has were spelled letter by letter ("G-L-I-N-D-A", heard on 29 Nov 2026).
    @Test(.enabled(if: KokoroPhonemizer(british: false)?.canGuess == true, "spelling-to-sound model not bundled"))
    func namesAreGuessedNotSpelled() throws {
        let p = try #require(KokoroPhonemizer(british: false))
        let glinda = p.phonemes(for: "Glinda")
        #expect(glinda.hasPrefix("ɡl") && glinda.contains("nd"), "Glinda → \(glinda)")
        for name in ["Glinda", "Fiyero", "Nessarose", "Dillamond", "Zarnok"] {
            let ps = p.phonemes(for: name)
            #expect(!ps.contains("ʤˌi") && !ps.contains("ˌɛf") && !ps.contains("ˌɛn"), "\(name) spelled: \(ps)")
        }
        #expect(p.phonemes(for: "Glindaaa") == glinda)
        #expect(p.phonemes(for: "Nooo") == p.phonemes(for: "No"), "a stretched word still comes from the lexicon")
        let gb = try #require(KokoroPhonemizer(british: true))
        #expect(gb.phonemes(for: "Glinda").hasPrefix("ɡl"))
    }

    /// Kokoro rushes a phrase's last sound when nothing follows it (the "ch" of "spinach").
    @Test func phrasesEndWithAStop() {
        #expect(KokoroEngine.closed("spˈɪnɪʧ") == "spˈɪnɪʧ.")
        #expect(KokoroEngine.closed("wˌʌts ðˈæt?") == "wˌʌts ðˈæt?")
        #expect(KokoroEngine.closed("") == "")
    }

    @Test func longPhonemesSplitAtTheBestMark() {
        let a = String(repeating: "x", count: 50), b = String(repeating: "y", count: 50)
        #expect(KokoroEngine.chunks("\(a). \(b), \(a)", limit: 120) == ["\(a).", "\(b), \(a)"])
        #expect(KokoroEngine.chunks("\(a), \(b) \(a)", limit: 120) == ["\(a),", "\(b) \(a)"])
        #expect(KokoroEngine.chunks("\(a) \(b) \(a)", limit: 120) == ["\(a) \(b)", a])
        #expect(KokoroEngine.chunks(String(repeating: "z", count: 250), limit: 120).map(\.count) == [120, 120, 10])
        #expect(KokoroEngine.chunks("ˈhɛloʊ.") == ["ˈhɛloʊ."])
        #expect(KokoroEngine.chunks("").isEmpty)
    }

    /// A typed message longer than the decoder's 37.5 s used to come out in the system voice, and
    /// one over 510 phonemes lost its end.
    @Test(.timeLimit(.minutes(3))) func rendersALongMessageInPieces() async throws {
        let voice = try #require(KokoroVoices.voice(for: "hum.kokoro.af_heart"))
        let sentence = "We went to the park after lunch and played on the swings for a long time with my friends."
        let text = Array(repeating: sentence, count: 10).joined(separator: " ")
        let p = try #require(KokoroPhonemizer(british: false))
        #expect(p.phonemes(for: text).unicodeScalars.count > 510)
        let samples = await KokoroEngine.shared.render(text, voice: voice, rate: 0.5, pitch: 1)
        let seconds = Double(samples.count) / AudioConstants.sampleRate
        #expect(seconds > 40, "rendered \(seconds) s")
    }

    @Test(.timeLimit(.minutes(2))) func rendersAPhrase() async throws {
        let voice = try #require(KokoroVoices.voice(for: "hum.kokoro.af_heart"))
        let samples = await KokoroEngine.shared.render("No thank you.", voice: voice, rate: 0.5, pitch: 1)
        let seconds = Double(samples.count) / AudioConstants.sampleRate
        #expect((0.8...2.0).contains(seconds), "rendered \(seconds) s")
        let finite = samples.allSatisfy { $0.isFinite }
        let peak = samples.map(abs).max() ?? 0
        #expect(finite)
        #expect(peak > 0.05, "audio is silent")
    }

    @Test(.timeLimit(.minutes(2))) func pitchRaisesF0() async throws {
        let voice = try #require(KokoroVoices.voice(for: "hum.kokoro.af_heart"))
        let normal = await KokoroEngine.shared.render("Help me.", voice: voice, rate: 0.5, pitch: 1)
        let higher = await KokoroEngine.shared.render("Help me.", voice: voice, rate: 0.5, pitch: 1.35)
        let ratio = Self.medianPitch(higher) / Self.medianPitch(normal)
        #expect((1.2...1.5).contains(ratio), "pitch ratio \(ratio)")
    }

    /// Median pitch in Hz over loud 40 ms frames, by autocorrelation (lags for 80–500 Hz).
    static func medianPitch(_ s: [Float]) -> Double {
        let rate = Int(AudioConstants.sampleRate), frame = rate / 25
        let lags = (rate / 500)...(rate / 80)
        var estimates: [Double] = []
        for start in stride(from: 0, to: s.count - frame - lags.upperBound, by: frame / 2) {
            let x = Array(s[start..<(start + frame + lags.upperBound)])
            let energy = x.prefix(frame).reduce(0) { $0 + $1 * $1 }
            guard energy > Float(frame) * 1e-3 else { continue }
            var best = 0, bestScore: Float = 0
            for lag in lags {
                var score: Float = 0
                for i in 0..<frame { score += x[i] * x[i + lag] }
                if score > bestScore { bestScore = score; best = lag }
            }
            if bestScore > 0.5 * energy { estimates.append(Double(rate) / Double(best)) }
        }
        guard !estimates.isEmpty else { return 0 }
        return estimates.sorted()[estimates.count / 2]
    }

    /// A board pre-renders all its tiles. Kokoro can't speak live, so a tapped tile that is still
    /// waiting in that queue must move to the front, or it stays silent until its turn (minutes on a
    /// big board, the bug seen on 28 Nov 2026).
    @Test(.timeLimit(.minutes(3))) func aTappedTileJumpsThePreRenderQueue() async throws {
        let speech = SpeechService(voice: .init(identifier: "hum.kokoro.af_heart", rate: 0.5, pitch: 1, volume: 1))
        let take = Int.random(in: 1000...9999)  // new text, so nothing comes from the disk cache
        let texts = (1...10).map { "Tile \($0), take \(take)." }
        speech.prepare(texts)
        speech.speak(texts[9])
        while !speech.isReady(texts[9]) { try await Task.sleep(for: .milliseconds(20)) }
        let waiting = speech.pendingRenders
        #expect(waiting >= 7, "the tapped tile waited for \(9 - waiting) others")
        #expect(speech.engine.sampler.isPlaying, "it plays as soon as it's ready")
        await speech.waitUntilIdle()
    }

    @Test func otherVoicesAreNotKokoro() {
        #expect(KokoroVoices.voice(for: "com.apple.voice.premium.en-US.Zoe") == nil)
        #expect(KokoroVoices.voice(for: "hum.kokoro.not_a_voice") == nil)
    }
}
