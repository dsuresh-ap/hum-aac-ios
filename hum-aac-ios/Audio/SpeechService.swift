// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import Observation

/// What the app calls to make a tile speak. Owns the engine, the cache and the pre-render queue.
///
/// Tap path (`speak`): look up a clip in memory → `sampler.trigger`. Nothing else. If the clip is not
/// ready yet, speak live with `AVSpeechSynthesizer` (target < 150 ms) and render it for next time.
@MainActor
@Observable
final class SpeechService {
    struct VoiceSettings: Equatable {
        var identifier: String
        var rate: Double
        var pitch: Double
        var volume: Double
    }

    @ObservationIgnored let engine = AudioEngine()
    @ObservationIgnored let cache = ClipCache()
    @ObservationIgnored let latency = LatencyProbe()
    @ObservationIgnored private let renderer = SpeechRenderer()
    @ObservationIgnored private let liveSynth = AVSpeechSynthesizer()
    @ObservationIgnored private var nextToken: UInt64 = 0
    @ObservationIgnored private var queue: [SpeechKey] = []
    @ObservationIgnored private var queued: Set<SpeechKey> = []
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    /// The current voice, looked up ahead of time so a tap doesn't wait for the speech service.
    @ObservationIgnored private var liveVoice: AVSpeechSynthesisVoice?
    /// Recorded audio clips, decoded when the board loads (keyed by tile ID + data size as a cheap version).
    @ObservationIgnored private var recordings: [String: PCMClip] = [:]
    /// A Kokoro clip to play as soon as it has rendered (Kokoro has no live mode).
    @ObservationIgnored private var playWhenReady: (key: SpeechKey, token: UInt64, tapTime: UInt64)?

    /// Number of clips waiting to render (for tests).
    private(set) var pendingRenders = 0
    private(set) var voice: VoiceSettings

    /// With no voice, speech starts in the system voice (an empty identifier) until `update(voice:)`.
    /// Finding the best voice can block for seconds after a reboot, so it never happens here.
    init(voice: VoiceSettings? = nil) {
        self.voice = voice ?? VoiceSettings(identifier: "", rate: 0.5, pitch: 1, volume: 1)
        lookUpLiveVoice()
    }

    private func lookUpLiveVoice() {
        let identifier = voice.identifier
        Task {
            let found = await SpeechRenderer.voice(identifier)
            if voice.identifier == identifier { liveVoice = found }
        }
    }

    func start() { engine.start() }
    func pause() { releaseTask?.cancel(); engine.pause(); liveSynth.stopSpeaking(at: .immediate) }

    /// Something is playing now: a rendered phrase, a recording or live speech.
    var isSpeaking: Bool { engine.sampler.isPlaying || liveSynth.isSpeaking }

    /// Cuts off whatever is playing (CarPlay's Stop button). The next tap speaks as usual.
    func stop() {
        engine.sampler.stopAll()
        liveSynth.stopSpeaking(at: .immediate)
    }

    // MARK: Sharing the car's speakers (CarPlay)

    @ObservationIgnored private var releaseTask: Task<Void, Never>?

    /// On while CarPlay is connected: other audio dips while a phrase plays and comes back up a moment
    /// after it ends (see `AudioEngine.sharesOutput`). Off again when the car disconnects.
    var sharesOutput: Bool {
        get { engine.sharesOutput }
        set {
            guard newValue != engine.sharesOutput else { return }
            engine.sharesOutput = newValue
            releaseTask?.cancel()
            // Running: set the session up again with (or without) ducking. Released: the next phrase does.
            if engine.isRunning { engine.start() }
        }
    }

    /// Gives the speakers back once nothing has played for about a second.
    private func releaseWhenQuiet() {
        guard engine.sharesOutput else { return }
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            var quietChecks = 0
            while quietChecks < 3 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, !Task.isCancelled else { return }
                quietChecks = engine.sampler.isPlaying || liveSynth.isSpeaking ? 0 : quietChecks + 1
            }
            guard let self, !Task.isCancelled, engine.sharesOutput else { return }
            engine.release()
        }
    }

    var retrigger: VoiceSampler.Mode {
        get { engine.sampler.mode }
        set { engine.sampler.mode = newValue }
    }

    /// Changing voice, rate or pitch changes every cache key, so the current board re-renders.
    func update(voice newVoice: VoiceSettings) {
        guard newVoice != voice else { return }
        let otherVoice = newVoice.identifier != voice.identifier
        voice = newVoice
        if otherVoice { liveVoice = nil; lookUpLiveVoice() }
        engine.volume = Float(newVoice.volume)
        // Clips still waiting in the old voice won't be used: drop them so the new ones come sooner.
        let stale = Set(queue.filter { $0 != key(for: $0.text) })
        queue.removeAll(where: stale.contains)
        queued.subtract(stale)
        pendingRenders = queue.count
    }

    func key(for text: String) -> SpeechKey {
        SpeechKey(text: text, voiceIdentifier: voice.identifier, rate: voice.rate, pitch: voice.pitch)
    }

    func isReady(_ text: String) -> Bool { cache.memory(for: key(for: text)) != nil }

    // MARK: Tap path

    /// Speaks a tile's phrase now. `recording` (a parent's voice) wins over TTS when present.
    /// - Parameter tapTime: `mach_absolute_time()` taken in the touch handler, for the latency probe.
    func speak(_ text: String, recordingID: String? = nil, tapTime: UInt64 = mach_absolute_time()) {
        // After the car speakers were given back (CarPlay), take them again for this phrase.
        if engine.isReleased { engine.start() }
        defer { releaseWhenQuiet() }
        nextToken &+= 1
        let token = nextToken
        if let recordingID, let clip = recordings[recordingID] {
            stopLive()
            engine.sampler.trigger(clip, token: token)
            latency.track(token: token, tapTime: tapTime, sampler: engine.sampler, outputLatency: engine.outputLatency, cached: true)
            return
        }
        play(key(for: text), token: token, tapTime: tapTime)
    }

    /// Plays `text` once in another voice, for the voice list's preview button.
    func preview(_ text: String, voiceIdentifier: String) {
        nextToken &+= 1
        play(SpeechKey(text: text, voiceIdentifier: voiceIdentifier, rate: voice.rate, pitch: voice.pitch),
             token: nextToken, tapTime: mach_absolute_time())
    }

    private func play(_ key: SpeechKey, token: UInt64, tapTime: UInt64) {
        if let clip = cache.memory(for: key) {
            stopLive()
            engine.sampler.trigger(clip, token: token)
            latency.track(token: token, tapTime: tapTime, sampler: engine.sampler, outputLatency: engine.outputLatency, cached: true)
        } else if KokoroVoices.voice(for: key.voiceIdentifier) != nil {
            // Kokoro can't speak live: render now (a fraction of a second) and play when it's ready.
            stopLive()
            engine.sampler.stopAll()
            playWhenReady = (key, token, tapTime)
            enqueue([key], urgent: true)
        } else {
            // Fallback: live speech now, and render in the background for next time.
            speakLive(key, tapTime: tapTime)
            enqueue([key], urgent: true)
        }
    }

    /// Plays the waiting Kokoro clip if `key` is it and nothing newer was tapped meanwhile.
    private func playIfWaiting(_ key: SpeechKey, clip: PCMClip?) {
        guard let waiting = playWhenReady, waiting.key == key else { return }
        playWhenReady = nil
        guard waiting.token == nextToken else { return }
        if let clip {
            engine.sampler.trigger(clip, token: waiting.token)
            latency.track(token: waiting.token, tapTime: waiting.tapTime, sampler: engine.sampler, outputLatency: engine.outputLatency, cached: false)
        } else {
            speakLive(key, tapTime: waiting.tapTime)  // Kokoro failed: say it in the system voice
        }
    }

    private func speakLive(_ key: SpeechKey, tapTime: UInt64) {
        engine.sampler.stopAll()
        if retrigger != .overlap, liveSynth.isSpeaking { liveSynth.stopSpeaking(at: .immediate) }
        // Just after a voice change the lookup may not be back yet: then look it up here.
        let synthVoice = key.voiceIdentifier.isEmpty || liveVoice?.identifier == key.voiceIdentifier
            ? liveVoice : AVSpeechSynthesisVoice(identifier: key.voiceIdentifier)
        let utterance = SpeechRenderer.utterance(for: key, voice: synthVoice)
        utterance.volume = Float(voice.volume)
        liveSynth.speak(utterance)
        latency.recordUncached(tapTime: tapTime)
    }

    private func stopLive() {
        if liveSynth.isSpeaking, retrigger != .overlap { liveSynth.stopSpeaking(at: .immediate) }
    }

    // MARK: Pre-rendering

    /// Renders every phrase in `texts` ahead of time (current board first, then linked boards).
    func prepare(_ texts: [String]) {
        enqueue(texts.map(key(for:)), urgent: false)
    }

    /// Decodes recorded clips for the board that is about to show.
    func prepareRecordings(_ items: [(id: String, data: Data)]) {
        for item in items where recordings[item.id] == nil {
            let data = item.data
            Task.detached(priority: .userInitiated) {
                let clip = PCMClip.decode(fileData: data)
                await MainActor.run { if let clip { self.recordings[item.id] = clip } }
            }
        }
    }

    /// Decodes one recording right now, for a phrase said from Shortcuts or Siri (its board may not be showing).
    func loadRecording(id: String, data: Data) async {
        guard recordings[id] == nil else { return }
        let clip = await Task.detached(priority: .userInitiated) { PCMClip.decode(fileData: data) }.value
        if let clip { recordings[id] = clip }
    }

    private func enqueue(_ keys: [SpeechKey], urgent: Bool) {
        for key in keys where !key.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard cache.memory(for: key) == nil else { continue }
            if queued.contains(key) {
                // Already waiting (a board pre-render queues every tile): a tap moves it to the front.
                // Kokoro voices have no live fallback, so without this a tapped tile could wait minutes.
                if urgent, let i = queue.firstIndex(of: key), i > 0 {
                    queue.remove(at: i)
                    queue.insert(key, at: 0)
                }
                continue
            }
            queued.insert(key)
            if urgent { queue.insert(key, at: 0) } else { queue.append(key) }
        }
        pendingRenders = queue.count
        if renderTask == nil, !queue.isEmpty {
            renderTask = Task { await drain() }
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let key = queue.removeFirst()
            pendingRenders = queue.count
            // Disk first (fast), then synthesize.
            let cache = self.cache
            let fromDisk = await Task.detached(priority: .utility) { cache.loadFromDisk(key) }.value
            if let fromDisk {
                cache.insert(fromDisk, for: key)
                playIfWaiting(key, clip: fromDisk)
            } else {
                let samples = await renderer.render(key)
                if !samples.isEmpty {
                    let clip = PCMClip(samples: samples)
                    cache.insert(clip, for: key)
                    playIfWaiting(key, clip: clip)
                    Task.detached(priority: .background) { cache.saveToDisk(samples, key: key) }
                } else {
                    playIfWaiting(key, clip: nil)
                }
            }
            queued.remove(key)
        }
        pendingRenders = 0
        renderTask = nil
    }

    /// Waits until everything queued has rendered (tests).
    func waitUntilIdle() async {
        while let task = renderTask { await task.value }
    }
}
