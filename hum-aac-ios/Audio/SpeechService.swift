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
    @ObservationIgnored let cache: ClipCache
    @ObservationIgnored let latency = LatencyProbe()
    @ObservationIgnored private let renderer = SpeechRenderer()
    @ObservationIgnored private let liveSynth = AVSpeechSynthesizer()
    @ObservationIgnored private var nextToken: UInt64 = 0
    /// Phrases waiting to load or render, most urgent first.
    @ObservationIgnored private var queue: [SpeechKey] = []
    /// The phrase being loaded or rendered now.
    @ObservationIgnored private var rendering: SpeechKey?
    /// Phrases someone tapped before their clip was ready. They go first.
    @ObservationIgnored private var tapped: Set<SpeechKey> = []
    @ObservationIgnored private var request = Request()
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    /// The current voice, looked up ahead of time so a tap doesn't wait for the speech service.
    @ObservationIgnored private var liveVoice: AVSpeechSynthesisVoice?
    /// Recorded audio clips, decoded when the board loads (keyed by `AppModel.recordingKey`). About three
    /// minutes of sound; the board on screen always stays, so a recorded tile is never silent.
    @ObservationIgnored let recordings: ClipMemory<String>
    @ObservationIgnored private var boardRecordings: Set<String> = []

    /// Number of clips waiting to render (for tests).
    private(set) var pendingRenders = 0
    private(set) var voice: VoiceSettings

    /// With no voice, speech starts in the system voice (an empty identifier) until `update(voice:)`.
    /// Finding the best voice can block for seconds after a reboot, so it never happens here.
    init(voice: VoiceSettings? = nil, cache: ClipCache = ClipCache(), recordingLimit: Int = 32 * 1024 * 1024) {
        self.cache = cache
        self.recordings = ClipMemory(byteLimit: recordingLimit)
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

    func start() { engine.start(); noteUse() }
    func pause() {
        releaseTask?.cancel()
        restTask?.cancel()
        restTask = nil
        engine.pause()
        liveSynth.stopSpeaking(at: .immediate)
    }

    // MARK: Resting when nobody uses Hum

    /// How long after the last tap the engine pauses (see `AudioEngine.rest`). Tests make it shorter.
    @ObservationIgnored var restDelay: Duration = .seconds(60)
    @ObservationIgnored private var lastUse = ContinuousClock.now
    @ObservationIgnored private var restTask: Task<Void, Never>?

    /// Someone touched Hum: get the engine going again if it was resting, so the next tap is instant.
    func wake() {
        engine.wake()
        noteUse()
    }

    /// Starts the wait over. One task waits for as long as taps keep coming, so a tap only stores the time.
    private func noteUse() {
        lastUse = .now
        guard restTask == nil, engine.isRunning else { return }
        restTask = Task { [weak self] in
            while let wait = self?.timeUntilRest {
                try? await Task.sleep(for: wait, tolerance: .seconds(1))
                if Task.isCancelled { return }  // `pause` already forgot this task
            }
            self?.rest()
        }
    }

    /// Nil when it's time to rest. A long phrase plays to its end first.
    private var timeUntilRest: Duration? {
        let left = restDelay - (ContinuousClock.now - lastUse)
        if left > .zero { return left }
        return isSpeaking ? .seconds(1) : nil
    }

    private func rest() {
        restTask = nil
        engine.rest()
    }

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
                quietChecks = isSpeaking ? 0 : quietChecks + 1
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
        dropOutdatedRenders()
    }

    /// The parent's pronunciation list. Like a new voice, a change gives the phrases it touches new cache keys.
    private(set) var pronunciation = Pronunciation()

    func update(pronunciations entries: [PronunciationEntry]) {
        guard entries != pronunciation.entries else { return }
        pronunciation = Pronunciation(entries)
        dropOutdatedRenders()
    }

    /// Clips still waiting in the old voice or pronunciation won't be used: drop them so the new ones come sooner.
    private func dropOutdatedRenders() {
        queue.removeAll { $0 != key(for: $0.text) }
        tapped = tapped.filter { $0 == key(for: $0.text) }
        request.position = nil
        pendingRenders = queue.count
    }

    func key(for text: String) -> SpeechKey {
        SpeechKey(text: text, voiceIdentifier: voice.identifier, rate: voice.rate, pitch: voice.pitch,
                  spokenAs: pronunciation.spoken(for: text))
    }

    func isReady(_ text: String) -> Bool { cache.memory(for: key(for: text)) != nil }

    // MARK: Tap path

    /// Speaks a tile's phrase now. `recording` (a parent's voice) wins over TTS when present.
    /// - Parameter tapTime: `mach_absolute_time()` taken in the touch handler, for the latency probe.
    func speak(_ text: String, recordingID: String? = nil, tapTime: UInt64 = mach_absolute_time()) {
        // After the car speakers were given back (CarPlay), take them again for this phrase.
        if engine.isReleased { engine.start() }
        wake()
        defer { releaseWhenQuiet() }
        nextToken &+= 1
        let token = nextToken
        let key = key(for: text)
        if let clip = recordingID.flatMap({ recordings.memory(for: $0) }) ?? cache.memory(for: key) {
            stopLive()
            engine.sampler.trigger(clip, token: token)
            latency.track(token: token, tapTime: tapTime, sampler: engine.sampler, outputLatency: engine.outputLatency, cached: true)
        } else {
            // Fallback: live speech now, and render in the background for next time.
            speakLive(key)
            renderNext(key)
        }
    }

    /// Says `text` exactly as written, without the pronunciation list, so a parent can try a spelling.
    /// Nothing is kept for later.
    func tryOut(_ text: String) {
        if engine.isReleased { engine.start() }
        wake()
        defer { releaseWhenQuiet() }
        nextToken &+= 1
        speakLive(SpeechKey(text: text, voiceIdentifier: voice.identifier, rate: voice.rate, pitch: voice.pitch))
    }

    private func speakLive(_ key: SpeechKey) {
        engine.sampler.stopAll()
        if retrigger != .overlap, liveSynth.isSpeaking { liveSynth.stopSpeaking(at: .immediate) }
        // Just after a voice change the lookup may not be back yet: then look it up here.
        let synthVoice = key.voiceIdentifier.isEmpty || liveVoice?.identifier == key.voiceIdentifier
            ? liveVoice : AVSpeechSynthesisVoice(identifier: key.voiceIdentifier)
        let utterance = SpeechRenderer.utterance(for: key, voice: synthVoice)
        utterance.volume = Float(voice.volume)
        liveSynth.speak(utterance)
        latency.recordUncached()
    }

    private func stopLive() {
        if liveSynth.isSpeaking, retrigger != .overlap { liveSynth.stopSpeaking(at: .immediate) }
    }

    // MARK: Pre-rendering

    /// What the board on screen asked for. `prepare` calls made one right after another are one request:
    /// the board itself first, then the boards it links to.
    private struct Request {
        /// Where the request's next phrase goes in the queue. Nil once the request is complete.
        var position: Int?
        /// Every phrase in the request, so one that's on two boards keeps its earlier place.
        var keys: Set<SpeechKey> = []
        /// The phrases of the first call: the board on screen.
        var boardKeys: Set<SpeechKey> = []
        /// `ClipCache.clock` when it began: clips used after this belong to the request.
        var start: UInt64 = 0
        /// The memory cache is full of this request's own clips.
        var memoryIsFull = false
    }

    /// Gets every phrase in `texts` ready ahead of time (current board first, then linked boards). The
    /// newest request goes before older ones, so the board on screen never waits for the last one's links.
    func prepare(_ texts: [String]) {
        let keys = texts.map(key(for:)).filter { !Self.isBlank($0) }
        if request.position == nil { beginRequest(board: keys) }
        let position = request.position ?? 0
        var wanted: [SpeechKey] = []
        for key in keys where request.keys.insert(key).inserted {
            guard cache.memory(for: key) == nil, key != rendering, !tapped.contains(key) else { continue }
            wanted.append(key)
        }
        guard !wanted.isEmpty else { return }
        // Phrases an older request left waiting move up; they are not queued twice.
        if queue.count > position {
            let moving = Set(wanted)
            queue.removeAll(where: moving.contains)
        }
        queue.insert(contentsOf: wanted, at: position)
        request.position = position + wanted.count
        startDraining()
    }

    private func beginRequest(board: [SpeechKey]) {
        keepBoardInMemory()
        // Tapped phrases stay at the front of the queue.
        request = Request(position: queue.prefix(while: tapped.contains).count, boardKeys: Set(board), start: cache.clock)
        // The next `prepare` after this turn of the main actor is a new request.
        Task { request.position = nil }
    }

    /// Marks the board on screen as just used, so its clips are the last to be evicted.
    private func keepBoardInMemory() {
        for key in request.boardKeys { _ = cache.memory(for: key) }
    }

    /// Someone tapped this phrase before its clip was ready: get it ready before anything else.
    private func renderNext(_ key: SpeechKey) {
        guard !Self.isBlank(key) else { return }
        tapped.insert(key)
        request.position = nil
        if key != rendering {
            queue.removeAll { $0 == key }
            queue.insert(key, at: 0)
        }
        startDraining()
    }

    private static func isBlank(_ key: SpeechKey) -> Bool {
        key.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Decodes recorded clips for a board. The ones of the board `onScreen` are never evicted.
    func prepareRecordings(_ items: [(id: String, data: Data)], onScreen: Bool) {
        if onScreen { boardRecordings = Set(items.map(\.id)) }
        for item in items where recordings.memory(for: item.id) == nil {
            Task { await loadRecording(id: item.id, data: item.data) }
        }
    }

    /// Decodes one recording right now, for a phrase said from Shortcuts or Siri (its board may not be showing).
    func loadRecording(id: String, data: Data) async {
        guard recordings.memory(for: id) == nil else { return }
        let clip = await Task.detached(priority: .userInitiated) { PCMClip.decode(fileData: data) }.value
        if let clip { recordings.insert(clip, for: id, keeping: boardRecordings) }
    }

    private func startDraining() {
        pendingRenders = queue.count
        if renderTask == nil, !queue.isEmpty {
            renderTask = Task { await drain() }
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let key = queue.removeFirst()
            request.position = nil
            pendingRenders = queue.count
            rendering = key
            await makeReady(key)
            rendering = nil
            tapped.remove(key)
        }
        pendingRenders = 0
        renderTask = nil
    }

    /// Disk first (fast), then synthesize.
    private func makeReady(_ key: SpeechKey) async {
        let cache = self.cache
        if request.memoryIsFull, !mustKeep(key) {
            // No room in memory: being on disk is enough until the child opens that board.
            let saved = await Task.detached(priority: .utility) { cache.isOnDisk(key) }.value
            // Checked again: the child may have tapped it or opened its board meanwhile.
            if saved, request.memoryIsFull, !mustKeep(key) { return }
        }
        if let clip = await Task.detached(priority: .utility, operation: { cache.loadFromDisk(key) }).value {
            keep(clip, for: key)
            return
        }
        let samples = await renderer.render(key)
        guard !samples.isEmpty else { return }
        keep(PCMClip(samples: samples), for: key)
        Task.detached(priority: .background) { cache.saveToDisk(samples, key: key) }
    }

    /// Tapped phrases and the board on screen always get a place in memory. Linked boards get what's left.
    private func mustKeep(_ key: SpeechKey) -> Bool { tapped.contains(key) || request.boardKeys.contains(key) }

    private func keep(_ clip: PCMClip, for key: SpeechKey) {
        if mustKeep(key) {
            keepBoardInMemory()
            cache.insert(clip, for: key)
        } else if !cache.insertIfRoom(clip, for: key, keepingUsedAfter: request.start) {
            request.memoryIsFull = true
        }
    }

    /// Waits until everything queued has rendered (tests).
    func waitUntilIdle() async {
        while let task = renderTask { await task.value }
    }
}
