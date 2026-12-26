// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import Hum

/// Speed measurements, not pass/fail tests. They only run when the file `TestFixtures/Local/perf` exists
/// (the folder is not in git), and write their numbers to `TestFixtures/Local/perf-results.json`.
/// Compare runs from the same machine, simulator and build settings only. See docs/PERFORMANCE.md.
private nonisolated enum Perf {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestFixtures/Local")
    static var enabled: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("perf").path) }

    static let boards = 40, rows = 4, columns = 6
    /// Folder tiles on Home.
    static let folders = 12
}

@MainActor
@Suite("Performance", .serialized, .enabled(if: Perf.enabled))
struct PerformanceTests {
    /// Stores stay open until the run ends (see TestSupport.swift).
    private static var kept: [AppModel] = []

    private struct Numbers: Codable { var medianMs, minMs, maxMs: Double; var runs: Int }

    /// Times `body`, which returns nothing and runs on the main actor, `runs` times.
    private func measure(_ runs: Int, setUp: () throws -> Void = {}, _ body: () throws -> Void) throws -> Numbers {
        var times: [Double] = []
        for _ in 0..<runs {
            try setUp()
            let start = ContinuousClock.now
            try body()
            times.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        times.sort()
        return Numbers(medianMs: times[times.count / 2], minMs: times[0], maxMs: times[times.count - 1], runs: runs)
    }

    /// A big family setup: 40 boards of 24 tiles. Every tile has a photo, every fourth a recording, and
    /// Home's first 12 tiles open other boards.
    private func makeStore(at url: URL) throws {
        let container = try open(url)
        let context = ModelContext(container)
        let audio = try recordingData(seconds: 2)
        let pictures = try (0..<48).map(picture)
        let boards = (0..<Perf.boards).map {
            Board(name: "Board \($0)", rows: Perf.rows, columns: Perf.columns, isHome: $0 == 0)
        }
        boards.forEach(context.insert)
        for (b, board) in boards.enumerated() {
            for i in 0..<(Perf.rows * Perf.columns) {
                let tile = Tile(label: "tile \(b) \(i)", spokenText: "Let's look at number \(b) \(i)!",
                                row: i / Perf.columns, column: i % Perf.columns)
                context.insert(tile)
                tile.imageData = pictures[(b * 24 + i) % pictures.count]
                if i % 4 == 3 { tile.audioData = audio + Data("\(b)-\(i)".utf8) }
                if b == 0, i < Perf.folders { tile.linkedBoardID = boards[i + 1].id }
                tile.board = board
            }
        }
        try context.save()
    }

    private func open(_ url: URL) throws -> ModelContainer {
        let schema = Schema(HumSchema.models)
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration("Perf", schema: schema, url: url, cloudKitDatabase: .none)])
    }

    /// A 512 px JPEG with some detail in it.
    private func picture(seed: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        var random = UInt64(seed &+ 1) &* 0x9E37_79B9_7F4A_7C15
        for _ in 0..<400 {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            let part = { (shift: UInt64) in CGFloat((random >> shift) & 0xFF) / 255 }
            context.setFillColor(CGColor(red: part(8), green: part(16), blue: part(24), alpha: 1))
            context.fillEllipse(in: CGRect(x: part(32) * 480, y: part(40) * 480, width: part(48) * 90, height: part(56) * 90))
        }
        let data = NSMutableData()
        let type = UTType.jpeg.identifier as CFString
        let target = try #require(CGImageDestinationCreateWithData(data, type, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        CGImageDestinationFinalize(target)
        return data as Data
    }

    /// A model on the store, as if the app had just opened. Every phrase already has a clip, so the
    /// speech service has nothing to render while we measure.
    private func openModel(_ url: URL) throws -> AppModel {
        let defaults = try #require(UserDefaults(suiteName: "HumPerf-\(UUID().uuidString)"))
        let model = AppModel(container: try open(url), settings: DeviceSettings(defaults: defaults), history: SpeechHistory(fileURL: nil))
        for b in 0..<Perf.boards {
            for i in 0..<(Perf.rows * Perf.columns) {
                model.speech.cache.insert(PCMClip(samples: [Float](repeating: 0.1, count: 4800)),
                                          for: model.speech.key(for: "Let's look at number \(b) \(i)!"))
            }
        }
        Self.kept.append(model)
        return model
    }

    @Test func measureEverything() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HumPerf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Perf.store")
        try makeStore(at: url)
        var results: [String: Numbers] = [:]

        // The first board after opening the app.
        var fresh = try openModel(url)
        results["launch.goHome.cold"] = try measure(5, setUp: { fresh = try openModel(url) }) { fresh.goHome() }

        let model = try openModel(url)
        model.goHome()
        let folderCells = try #require(model.snapshot).cells.joined().compactMap { $0 }.filter { $0.linkedBoardExists }
        #expect(folderCells.count == Perf.folders)

        // Folders: the first time each opens, then again.
        var next = 0
        results["tap.folder.first"] = try measure(folderCells.count, setUp: { model.goHome() }) {
            model.tap(folderCells[next], tapTime: mach_absolute_time())
            next += 1
        }
        next = 0
        results["tap.folder.again"] = try measure(33, setUp: { model.goHome() }) {
            model.tap(folderCells[next % folderCells.count], tapTime: mach_absolute_time())
            next += 1
        }
        results["goHome.warm"] = try measure(30, setUp: { model.open(boardID: folderCells[0].linkedBoardID!) }) { model.goHome() }

        // An ordinary tile, with a full history.
        for i in 0..<500 { model.history.add(label: "\(i)", spokenText: "Phrase \(i)", function: nil, colorHex: nil) }
        let plain = try #require(model.snapshot?.cells.joined().compactMap { $0 }.first { $0.linkedBoardID == nil && $0.recordingKey == nil })
        results["tap.plain"] = try measure(500) { model.tap(plain, tapTime: mach_absolute_time()) }

        // The first tap after nobody used Hum for a while: the audio engine starts again first.
        model.speech.start()
        results["tap.afterRest"] = try measure(20, setUp: { model.speech.engine.rest() }) { model.tap(plain, tapTime: mach_absolute_time()) }
        model.speech.pause()

        // What every iCloud change costs before the board refreshes.
        results["sync.resolve"] = try measure(20) { SyncResolver.resolve(in: model.context) }

        // Word finder.
        let boards = model.store.boards()
        var finder = WordFinder(boards: boards)
        results["finder.build"] = try measure(5) { finder = WordFinder(boards: boards) }
        results["finder.search"] = try measure(10) { _ = finder.search("number 7") }

        // The audio thread, per 1000 buffers of 5 ms.
        let sampler = VoiceSampler()
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 240)
        defer { buffer.deallocate() }
        let render = { for _ in 0..<1000 { sampler.render(into: buffer, frameCount: 240, hostTime: 0) } }
        results["audio.render1000.idle"] = try measure(20, render)
        let long = PCMClip(samples: [Float](repeating: 0.1, count: 480_000))
        results["audio.render1000.speaking"] = try measure(20, setUp: { sampler.trigger(long, token: 1) }, render)

        // One history save.
        let entries = model.history.entries
        results["history.encode500"] = try measure(20) { _ = try JSONEncoder().encode(entries) }

        // Clips coming back from disk, as after every launch: 100 phrases of 1.5 s.
        let cacheFolder = folder.appendingPathComponent("Speech")
        let writer = ClipCache(directory: cacheFolder)
        let samples = [Float](repeating: 0.1, count: 72_000)
        let keys = (0..<100).map { SpeechKey(text: "phrase \($0)", voiceIdentifier: "", rate: 0.5, pitch: 1) }
        for key in keys { writer.saveToDisk(samples, key: key) }
        results["clips.loadFromDisk100"] = try measure(10) { for key in keys { _ = writer.loadFromDisk(key) } }
        results["clips.trimSilence"] = try measure(20) { _ = PCMClip.trimSilence(samples) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: Perf.folder.appendingPathComponent("perf-results.json"))
    }
}
