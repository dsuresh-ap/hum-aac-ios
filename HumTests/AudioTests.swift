// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import AVFoundation
@testable import Hum

/// Drives the real-time sampler offline, buffer by buffer, exactly as the audio thread would.
struct SamplerHarness {
    let sampler = VoiceSampler()
    static let bufferFrames = 240  // 5 ms at 48 kHz, our preferred I/O buffer
    var output: [Float] = []
    var host: UInt64 = 1

    mutating func render(frames: Int) {
        var remaining = frames
        var buffer = [Float](repeating: 0, count: Self.bufferFrames)
        while remaining > 0 {
            let n = min(remaining, Self.bufferFrames)
            buffer.withUnsafeMutableBufferPointer { sampler.render(into: $0.baseAddress!, frameCount: n, hostTime: host) }
            output += buffer.prefix(n)
            host += 1
            remaining -= n
        }
    }

    /// Largest jump between neighbouring samples: a click/pop shows up as a big jump.
    var maxStep: Float {
        zip(output, output.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }
}

/// A steady, loud clip: worst case for clicks when it is cut off.
func loudClip(seconds: Double = 1) -> PCMClip {
    PCMClip(samples: [Float](repeating: 0.6, count: Int(AudioConstants.sampleRate * seconds)))
}

@Suite("Audio sampler")
struct AudioSamplerTests {
    @Test func everyTapStartsAtTwentyTapsASecondForThirtySeconds() {
        var h = SamplerHarness()
        h.sampler.mode = .restart
        let clip = loudClip(seconds: 0.8)
        let framesBetweenTaps = Int(AudioConstants.sampleRate / 20)
        var dropped = 0
        for token in 1...UInt64(20 * 30) {
            h.sampler.trigger(clip, token: token)
            h.render(frames: framesBetweenTaps)
            if h.sampler.startInfo(for: token) == nil { dropped += 1 }
            if h.output.count > 48_000 { h.output.removeFirst(h.output.count - 48_000) }  // keep memory flat
        }
        #expect(dropped == 0)
        #expect(h.maxStep < 0.05, "a retrigger produced a click")
    }

    @Test func restartCutsTheOldSoundWithAFadeNotAClick() {
        var h = SamplerHarness()
        h.sampler.trigger(loudClip(), token: 1)
        h.render(frames: 4800)
        let cutAt = h.output.count
        h.sampler.trigger(loudClip(), token: 2)
        h.render(frames: 4800)
        #expect(h.maxStep < 0.05)
        // During the 3 ms crossfade both voices sound briefly; after it, only the new one remains.
        let afterFade = h.output[(cutAt + 2 * AudioConstants.fadeOutFrames)...]
        #expect(afterFade.allSatisfy { abs($0 - 0.6) < 0.001 })
    }

    @Test func overlapPlaysBothAtOnce() {
        var h = SamplerHarness()
        h.sampler.mode = .overlap
        h.sampler.trigger(loudClip(), token: 1)
        h.render(frames: 480)
        h.sampler.trigger(loudClip(), token: 2)
        h.render(frames: 4800)
        #expect((h.output.max() ?? 0) > 1.0 - 0.001)  // 0.6 + 0.6, soft-clipped at 1.0
        #expect(h.sampler.startInfo(for: 2) != nil)
    }

    @Test func finishModePlaysTheLatestTapAfterTheCurrentOne() {
        var h = SamplerHarness()
        h.sampler.mode = .finish
        h.sampler.trigger(loudClip(seconds: 0.2), token: 1)
        h.render(frames: 480)
        h.sampler.trigger(loudClip(seconds: 0.2), token: 2)
        h.sampler.trigger(loudClip(seconds: 0.2), token: 3)  // latest wins
        h.render(frames: 4800)
        #expect(h.sampler.startInfo(for: 2) == nil)
        h.render(frames: 9600)
        #expect(h.sampler.startInfo(for: 3) != nil)
    }

    @Test func clipsStartWithoutAClickFromSilence() {
        var h = SamplerHarness()
        h.render(frames: 480)
        h.sampler.trigger(loudClip(), token: 1)
        h.render(frames: 480)
        #expect(h.maxStep < 0.05)
    }

    @Test func stopAllFadesEverything() {
        var h = SamplerHarness()
        h.sampler.trigger(loudClip(), token: 1)
        h.render(frames: 480)
        h.sampler.stopAll()
        h.render(frames: 480)
        #expect(!h.sampler.isPlaying)
        #expect(h.output.suffix(100).allSatisfy { $0 == 0 })
    }
}

@MainActor
@Suite("Speech cache")
struct SpeechCacheTests {
    @Test func trimRemovesLeadingSilence() {
        let samples = [Float](repeating: 0, count: 4800) + [Float](repeating: 0.5, count: 4800) + [Float](repeating: 0, count: 4800)
        let trimmed = PCMClip.trimSilence(samples)
        #expect(trimmed.count < 4800 + 2400)
        #expect(trimmed.prefix(200).contains { $0 > 0.4 })
    }

    /// HUM-048: the synthesizer's ~11 ms chunks are resampled as one phrase, so there's no glitch (heard
    /// as static or hiss) at each chunk edge, and the clip has the length it should.
    @Test func chunkedSpeechResamplesWithoutEdgeGlitches() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let box = SampleBox()
        let total = 256 * 40
        for start in stride(from: 0, to: total, by: 256) {
            let chunk = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
            for i in 0..<256 { chunk.floatChannelData![0][i] = 0.5 * sin(2 * .pi * 440 * Float(start + i) / 22_050) }
            chunk.frameLength = 256
            box.append(chunk)
        }
        let out = box.resampled()
        let expected = Double(total) * 48_000 / 22_050
        #expect(abs(Double(out.count) - expected) < 64)
        // A clean 440 Hz sine at 48 kHz bends by at most ~0.002 per sample. Ignore the converter's
        // own ramp at the very start and end.
        let middle = out[2000..<(out.count - 2000)]
        let bends = zip(middle.dropFirst(2), zip(middle.dropFirst(), middle)).map { abs($0 - 2 * $1.0 + $1.1) }
        #expect((bends.max() ?? 1) < 0.005)
    }

    /// HUM-048: a rendered phrase ends in silence, so stopping never clicks.
    @Test func trimmedClipsEndInSilence() {
        let samples = [Float](repeating: 0.3, count: 9600) + [Float](repeating: 0.002, count: 4800)
        let trimmed = PCMClip.trimSilence(samples)
        #expect(trimmed.last == 0)
    }

    @Test func keyChangesWhenVoiceSettingsChange() {
        let a = SpeechKey(text: "Hi!", voiceIdentifier: "v1", rate: 0.5, pitch: 1)
        var b = a
        b.rate = 0.6
        #expect(a.fileName != b.fileName)
        var c = a
        c.voiceIdentifier = "v2"
        #expect(a.fileName != c.fileName)
    }

    @Test func lruEvictsTheOldestClipOverTheLimit() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID())")
        let cache = ClipCache(byteLimit: 1_000_000, directory: dir)
        let clip = { PCMClip(samples: [Float](repeating: 0.1, count: 100_000)) }  // 400 KB each
        let keys = (0..<3).map { SpeechKey(text: "p\($0)", voiceIdentifier: "v", rate: 0.5, pitch: 1) }
        cache.insert(clip(), for: keys[0])
        cache.insert(clip(), for: keys[1])
        _ = cache.memory(for: keys[0])  // touch 0, so 1 is now the oldest
        cache.insert(clip(), for: keys[2])
        #expect(cache.memory(for: keys[1]) == nil)
        #expect(cache.memory(for: keys[0]) != nil)
        #expect(cache.bytes <= 1_000_000)
    }

    @Test func diskCacheRoundTrips() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID())")
        let cache = ClipCache(directory: dir)
        let key = SpeechKey(text: "Hi!", voiceIdentifier: "v", rate: 0.5, pitch: 1)
        cache.saveToDisk([0.1, 0.2, 0.3], key: key)
        let loaded = cache.loadFromDisk(key)
        #expect(loaded.map { Array($0.samples) } == [0.1, 0.2, 0.3])
    }

    /// The board on screen keeps its recordings even when they alone are over the limit.
    @Test func recordingsMakeRoomButNeverTheOnesOnScreen() {
        let clips = ClipMemory<String>(byteLimit: 4000)  // room for one clip of 1000 samples
        let clip = { PCMClip(samples: [Float](repeating: 0.1, count: 1000)) }
        for id in ["a", "b", "c"] { clips.insert(clip(), for: id, keeping: ["a", "b"]) }
        #expect(clips.memory(for: "a") != nil && clips.memory(for: "b") != nil)
        #expect(clips.memory(for: "c") != nil, "the newest is about to be played")
        // Another board shows: the old ones go.
        clips.insert(clip(), for: "d", keeping: ["d"])
        #expect(clips.count == 1 && clips.bytes == 4000)
        #expect(clips.memory(for: "d") != nil)
    }

    @Test func recordingsOfAnotherBoardAreLetGo() async throws {
        let speech = SpeechService(voice: .init(identifier: "test-voice", rate: 0.5, pitch: 1, volume: 1), recordingLimit: 1)
        let audio = try recordingData()
        speech.prepareRecordings([("home", audio), ("home 2", audio)], onScreen: true)
        while speech.recordings.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await speech.loadRecording(id: "car", data: audio)
        #expect(speech.recordings.memory(for: "home") != nil && speech.recordings.memory(for: "home 2") != nil)
        speech.prepareRecordings([("food", audio)], onScreen: true)
        while speech.recordings.memory(for: "food") == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(speech.recordings.count == 1)
    }

    @Test func oldSpeechFilesAreDeleted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HumPrune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ClipCache(directory: dir)
        func key(_ days: Int) -> SpeechKey { SpeechKey(text: "\(days)", voiceIdentifier: "", rate: 0.5, pitch: 1) }
        func age(_ days: Int) throws {
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(Double(-days) * 86_400)],
                                                  ofItemAtPath: dir.appendingPathComponent(key(days).fileName).path)
        }
        for days in [1, 5, 20, 40, 50] {
            cache.saveToDisk([Float](repeating: 0.1, count: 1000), key: key(days))
            try age(days)
        }
        #expect(cache.loadFromDisk(key(50)) != nil)  // used again today
        cache.prune()
        #expect([1, 5, 20, 40, 50].filter { cache.isOnDisk(key($0)) } == [1, 5, 20, 50], "unused for over 30 days")
        for days in [1, 5, 20] { try age(days) }  // `isOnDisk` counts as a use too
        cache.prune(diskLimit: 8000)
        #expect([1, 5, 20, 50].filter { cache.isOnDisk(key($0)) } == [1, 50], "the longest unused go first")
    }

    // MARK: Resting

    @Test func theEngineRestsWhenNobodyUsesHumAndATapWakesIt() async throws {
        let speech = SpeechService(voice: .init(identifier: "test-voice", rate: 0.5, pitch: 1, volume: 1))
        speech.cache.insert(loudClip(seconds: 0.4), for: speech.key(for: "Hi!"))
        speech.restDelay = .milliseconds(200)
        speech.start()
        try #require(speech.engine.isRunning, "no audio output on this machine")
        // A phrase longer than the wait plays to its end.
        speech.speak("Hi!")
        try await Task.sleep(for: .milliseconds(300))
        #expect(speech.engine.isRunning)
        try await eventually { speech.engine.isResting }
        #expect(!speech.engine.isRunning && !speech.isSpeaking)

        // A headphone or device change doesn't start it again.
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        #expect(speech.engine.isResting)

        speech.speak("Hi!")
        #expect(speech.engine.isRunning && !speech.engine.isResting)
        try await eventually { !speech.isSpeaking }  // it was really rendered
        try await eventually { speech.engine.isResting }

        // In the background a touch or board change doesn't wake it. Coming back does.
        speech.pause()
        speech.wake()
        #expect(!speech.engine.isRunning)
        speech.start()
        #expect(speech.engine.isRunning)
        speech.pause()
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func voiceChangeTriggersReRender() {
        let speech = SpeechService(voice: .init(identifier: "a", rate: 0.5, pitch: 1, volume: 1))
        let before = speech.key(for: "Hi!")
        speech.update(voice: .init(identifier: "b", rate: 0.5, pitch: 1, volume: 1))
        #expect(speech.key(for: "Hi!") != before)
        #expect(!speech.isReady("Hi!"))
    }

    @Test func startsInTheSystemVoiceWithoutALookup() {
        #expect(SpeechService().voice.identifier.isEmpty)
    }

    @Test func voiceChangeDropsClipsQueuedForTheOldVoice() {
        let speech = SpeechService(voice: .init(identifier: "a", rate: 0.5, pitch: 1, volume: 1))
        speech.prepare(["one", "two", "three"])
        #expect(speech.pendingRenders == 3)
        speech.update(voice: .init(identifier: "b", rate: 0.5, pitch: 1, volume: 1))
        #expect(speech.pendingRenders == 0)
    }

    @Test func defaultVoiceIsFoundAfterLaunchAndApplied() async {
        let model = makeModel()
        model.settings.voiceIdentifier = nil
        model.applySpeechSettings()
        await model.upgradeVoiceIfBetterInstalled()
        let expected = await VoiceCatalog.lookUp { VoiceCatalog.defaultIdentifier() } ?? nil
        #expect(model.defaultVoiceIdentifier == expected)
        #expect(model.speech.voice.identifier == model.defaultVoiceIdentifier ?? "")
    }

    @Test func engineSurvivesRestarts() {
        let engine = AudioEngine()
        engine.start()
        for _ in 0..<5 { engine.restart() }  // what an interruption or route change does
        #expect(engine.restartCount == 5)
        engine.pause()
        engine.start()
    }
}

@Suite("Voices")
struct VoiceTests {
    @Test func stylePresetsRoundTrip() {
        for style in VoiceStyle.allCases where style != .custom {
            let v = style.values!
            #expect(VoiceStyle.matching(rate: v.rate, pitch: v.pitch) == style)
        }
        #expect(VoiceStyle.matching(rate: 0.61, pitch: 1.7) == .custom)
    }

    @Test func youngerIsHigherAndSlower() {
        let natural = VoiceStyle.natural.values!, younger = VoiceStyle.younger.values!
        #expect(younger.pitch > natural.pitch)
        #expect(younger.rate < natural.rate)
    }

    @Test func catalogNeverOffersNoveltyVoicesAndPutsBestFirst() async {
        let voices = await VoiceCatalog.load()
        #expect(!voices.contains { $0.voiceTraits.contains(.isNoveltyVoice) })
        let qualities = voices.map(\.quality.rawValue)
        #expect(qualities == qualities.sorted(by: >))
    }
}
