// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CryptoKit

/// What a pre-rendered speech clip depends on. If any part changes, the clip is rendered again.
nonisolated struct SpeechKey: Hashable, Sendable {
    /// The phrase as the parent wrote it.
    var text: String
    var voiceIdentifier: String
    var rate: Double
    var pitch: Double
    /// What the voice reads instead, when the pronunciation list changes this phrase (Pronunciation.swift).
    var spokenAs: String? = nil

    /// What the voice reads.
    var spoken: String { spokenAs ?? text }

    /// Stable file name for the disk cache. Includes a format version so old caches are ignored.
    var fileName: String {
        // v2: phrases resampled in one pass (v1 clips have the chunk-edge hiss, BUGS.md HUM-048).
        let raw = "v2|\(Int(AudioConstants.sampleRate))|\(voiceIdentifier)|\(rate)|\(pitch)|\(spoken)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined() + ".f32"
    }
}

/// Clips in memory, up to a size limit. When it's full, the ones not used for longest go first.
@MainActor
class ClipMemory<Key: Hashable> {
    private var clips: [Key: PCMClip] = [:]
    private var lastUsed: [Key: UInt64] = [:]
    /// Goes up with every use, so a higher number in `lastUsed` means used more recently.
    private(set) var clock: UInt64 = 0
    private(set) var bytes = 0
    let byteLimit: Int
    /// Evicted clips stay alive a little longer, so the render thread never frees memory mid-play.
    private var graveyard: [(PCMClip, Date)] = []

    init(byteLimit: Int) { self.byteLimit = byteLimit }

    var count: Int { clips.count }

    /// Fast path for taps.
    func memory(for key: Key) -> PCMClip? {
        guard let clip = clips[key] else { return nil }
        clock += 1
        lastUsed[key] = clock
        return clip
    }

    /// Adds a clip and evicts old ones to make room, but never the clips in `keeping`, even over the limit.
    func insert(_ clip: PCMClip, for key: Key, keeping: Set<Key> = []) {
        if let old = clips[key] { bytes -= old.byteCount; retire(old) }
        clips[key] = clip
        bytes += clip.byteCount
        clock += 1
        lastUsed[key] = clock
        while bytes > byteLimit, let oldest = leastRecentlyUsed(except: { $0 == key || keeping.contains($0) }) { evict(oldest.key) }
    }

    /// Adds a clip made ahead of time, but only if it fits without evicting a clip used after `mark`
    /// (a value of `clock`). Returns false if there was no room.
    func insertIfRoom(_ clip: PCMClip, for key: Key, keepingUsedAfter mark: UInt64) -> Bool {
        while bytes + clip.byteCount > byteLimit {
            guard let oldest = leastRecentlyUsed(), oldest.value <= mark else { return false }
            evict(oldest.key)
        }
        insert(clip, for: key)
        return true
    }

    private func leastRecentlyUsed(except isKept: (Key) -> Bool = { _ in false }) -> (key: Key, value: UInt64)? {
        var oldest: (key: Key, value: UInt64)?
        for (key, value) in lastUsed where value < oldest?.value ?? .max && !isKept(key) { oldest = (key, value) }
        return oldest
    }

    private func evict(_ key: Key) {
        lastUsed[key] = nil
        guard let clip = clips.removeValue(forKey: key) else { return }
        bytes -= clip.byteCount
        retire(clip)
    }

    private func retire(_ clip: PCMClip) {
        let now = Date.now
        graveyard.removeAll { now.timeIntervalSince($0.1) > 60 }
        graveyard.append((clip, now))
    }
}

/// Two-level cache for rendered speech: memory (`ClipMemory`) and disk (Caches/Speech, rebuildable).
///
/// The tap path only touches `memory(for:)`, a dictionary lookup. Disk reads and writes happen on a
/// background queue.
@MainActor
final class ClipCache: ClipMemory<SpeechKey> {
    nonisolated let directory: URL

    init(byteLimit: Int = 64 * 1024 * 1024, directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Speech", isDirectory: true)
        self.directory = base
        super.init(byteLimit: byteLimit)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    // MARK: Disk

    nonisolated func loadFromDisk(_ key: SpeechKey) -> PCMClip? {
        let url = directory.appendingPathComponent(key.fileName)
        guard let data = try? Data(contentsOf: url), data.count >= MemoryLayout<Float>.size else { return nil }
        markUsed(url)
        return data.withUnsafeBytes { raw in
            PCMClip(copying: raw.bindMemory(to: Float.self))
        }
    }

    nonisolated func isOnDisk(_ key: SpeechKey) -> Bool {
        let url = directory.appendingPathComponent(key.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        markUsed(url)
        return true
    }

    /// A file's modification date says when it was last used. Written at most once a day.
    private nonisolated func markUsed(_ url: URL) {
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let date, Date.now.timeIntervalSince(date) > 24 * 60 * 60 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
    }

    /// Deletes clips not used for a month (an old voice, a phrase that's gone), then the longest unused
    /// while the rest are over the limit. Every one can be made again. Runs once at launch.
    nonisolated func prune(unusedFor age: TimeInterval = 30 * 24 * 60 * 60, diskLimit: Int = 500 * 1024 * 1024) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        let newestFirst = files.filter { $0.pathExtension == "f32" }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, used: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }.sorted { $0.used > $1.used }
        let cutoff = Date.now.addingTimeInterval(-age)
        var total = 0
        for file in newestFirst {
            total += file.size
            if file.used < cutoff || total > diskLimit { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    nonisolated func saveToDisk(_ samples: [Float], key: SpeechKey) {
        let url = directory.appendingPathComponent(key.fileName)
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: url, options: .atomic)
    }
}
