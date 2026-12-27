// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import Foundation
import Observation
import Testing
@testable import Hum

/// Work done ahead of time must help the board on screen, and must not be done twice.
@MainActor
@Suite("Speech made ahead of time")
struct EnergyTests {
    /// Every test clip is 1000 samples (4000 bytes).
    static let clipBytes = 4000

    /// A service whose memory holds `clips` test clips. `onDisk` phrases are already saved.
    func service(clips: Int, onDisk: [String]) -> SpeechService {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("EnergyTests-\(UUID().uuidString)")
        let speech = SpeechService(voice: .init(identifier: "test-voice", rate: 0.5, pitch: 1, volume: 1),
                                   cache: ClipCache(byteLimit: clips * Self.clipBytes, directory: folder))
        for text in onDisk { speech.cache.saveToDisk([Float](repeating: 0.1, count: 1000), key: speech.key(for: text)) }
        return speech
    }

    func phrases(_ board: String, _ count: Int = 4) -> [String] { (0..<count).map { "\(board) \($0)" } }

    func ready(_ speech: SpeechService, _ texts: [String]) -> Int { texts.filter(speech.isReady).count }

    /// Looks each time the queue gets shorter. (A loop that keeps checking would hold up the work itself.)
    @MainActor
    final class QueueWatcher {
        let speech: SpeechService
        let texts: [String]
        /// How many phrases were still waiting when all of `texts` were first ready.
        private(set) var waitingWhenReady: Int?

        init(speech: SpeechService, texts: [String]) { self.speech = speech; self.texts = texts }

        func watch() {
            withObservationTracking { _ = speech.pendingRenders } onChange: {
                MainActor.assumeIsolated {
                    if self.waitingWhenReady == nil, self.texts.allSatisfy(self.speech.isReady) {
                        self.waitingWhenReady = self.speech.pendingRenders
                    }
                    self.watch()
                }
            }
        }
    }

    @Test func linkedBoardsNeverPushOutTheBoardOnScreen() async {
        let home = phrases("home"), food = phrases("food"), play = phrases("play")
        let speech = service(clips: 6, onDisk: home + food + play)
        for _ in 0..<3 {
            for board in [home, food, play] { speech.prepare(board) }
            await speech.waitUntilIdle()
            #expect(ready(speech, home) == 4)
            #expect(ready(speech, food + play) == 2, "the rest of the memory holds linked phrases")
            #expect(speech.cache.bytes <= 6 * Self.clipBytes)
        }
    }

    @Test func openingALinkedBoardMakesItsPhrasesReady() async {
        let home = phrases("home"), food = phrases("food"), play = phrases("play")
        let speech = service(clips: 6, onDisk: home + food + play)
        for board in [home, food, play] { speech.prepare(board) }
        await speech.waitUntilIdle()
        speech.prepare(play)
        speech.prepare(home)
        await speech.waitUntilIdle()
        #expect(ready(speech, play) == 4)
    }

    /// The child opens a board while hundreds of Home's linked phrases still wait: the board's go first.
    @Test func theNewestBoardGoesFirst() async throws {
        let linked = phrases("linked", 200), food = phrases("food")
        let speech = service(clips: 300, onDisk: linked + food)
        speech.prepare(linked)
        speech.prepare(food)
        try await Task.sleep(for: .milliseconds(1))
        speech.prepare(food)
        let watcher = QueueWatcher(speech: speech, texts: food)
        watcher.watch()
        await speech.waitUntilIdle()
        #expect(watcher.waitingWhenReady ?? 0 > 0, "the other board's phrases are still waiting")
        #expect(ready(speech, linked + food) == 204, "and none of them is dropped")
    }

    @Test func aTappedPhraseIsKeptWithoutPushingOutTheBoard() async {
        let home = phrases("home"), food = phrases("food")
        let speech = service(clips: 6, onDisk: home + food + ["a whole sentence"])
        speech.prepare(home)
        speech.prepare(food)
        await speech.waitUntilIdle()
        speech.speak("a whole sentence")
        await speech.waitUntilIdle()
        #expect(speech.isReady("a whole sentence"))
        #expect(ready(speech, home) == 4)
    }

    @Test func aPhraseIsQueuedOnce() {
        let speech = service(clips: 100, onDisk: [])
        speech.prepare(["one", "two", "two", " "])
        speech.prepare(["two", "three"])
        #expect(speech.pendingRenders == 3)
        speech.speak("three")
        speech.speak("three")
        #expect(speech.pendingRenders == 3, "it moves to the front")
        speech.prepare(["three", "four"])
        #expect(speech.pendingRenders == 4)
    }

    @Test func theProbeOnlyMeasuresWhenAsked() async throws {
        let sampler = VoiceSampler(), probe = LatencyProbe()
        var buffer = [Float](repeating: 0, count: 240)
        sampler.trigger(PCMClip(samples: [0.1, 0.1]), token: 1)
        buffer.withUnsafeMutableBufferPointer { sampler.render(into: $0.baseAddress!, frameCount: 240, hostTime: 1) }
        probe.track(token: 1, tapTime: 0, sampler: sampler, outputLatency: 0, cached: true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(probe.samples.isEmpty)
        probe.isMeasuring = true
        probe.track(token: 1, tapTime: 0, sampler: sampler, outputLatency: 0, cached: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(probe.samples.count == 1)
    }

    // MARK: Editor pictures

    func picture(_ gray: CGFloat) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try #require(context.makeImage().flatMap { ImageProcessing.jpegData($0) })
    }

    @Test func aPictureIsDecodedOnceAndNeverMixedUp() throws {
        let first = try picture(0.2)
        // The same length and the same first bytes, but another picture.
        var second = first
        second[second.count - 3] ^= 1
        let a = try #require(PlatformImage.cachedThumbnail(first))
        let b = try #require(PlatformImage.cachedThumbnail(second))
        #expect(a !== b)
        #expect(PlatformImage.cachedThumbnail(Data(Array(first))) === a, "undo brings the first one back")
        #expect(PlatformImage.cachedThumbnail(second) === b)
    }
}
