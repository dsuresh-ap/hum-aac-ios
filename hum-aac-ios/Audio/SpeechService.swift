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
        forgetWaitingSentence()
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
        forgetWaitingSentence()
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
        waitingSentence = nil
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

    // MARK: Recordings and words in one go (sentence strip, history)

    /// One piece of a sentence: words for the voice, or a parent's recording.
    enum Part {
        case words(String)
        /// `words` are said instead if the recording can't be played.
        case recording(id: String, data: Data, words: String)

        var words: String {
            switch self {
            case .words(let text), .recording(_, _, let text): text
            }
        }
    }

    /// Which clip a part plays.
    private enum ClipID: Hashable {
        case speech(SpeechKey)
        case recording(String)
    }

    /// Sentences joined into one clip. Keeping them here also means the render thread never frees one.
    @ObservationIgnored private let joinedClips = ClipMemory<[ClipID]>(byteLimit: 8 * 1024 * 1024)
    /// The words of the sentence on the strip, so they are ready before it's tapped.
    @ObservationIgnored private var sentenceKeys: Set<SpeechKey> = []
    /// A sentence tapped before all its parts were ready, and when to stop waiting for them. Tapping it
    /// again keeps the same deadline, so quick taps can't push it back forever.
    @ObservationIgnored private var waitingSentence: (parts: [ClipID], deadline: ContinuousClock.Instant)?
    /// How long a tapped sentence waits for its parts before the live voice says the words instead.
    @ObservationIgnored var sentencePatience: Duration = .seconds(1)
    /// The silence between two parts.
    static let partGap = Int(AudioConstants.sampleRate * 0.12)

    /// Plays the parts in order as one clip, so a new tap restarts, overlaps or waits like with any phrase.
    /// If a part isn't ready, it starts when the last one is, unless something else was said meanwhile.
    /// Returns the wait, or nil if it's playing already.
    @discardableResult
    func speak(_ parts: [Part], tapTime: UInt64 = mach_absolute_time()) -> Task<Void, Never>? {
        guard !parts.isEmpty else { return nil }
        wake()
        nextToken &+= 1
        let token = nextToken
        if let clip = joinedClip(parts) {
            play(clip, token: token, tapTime: tapTime)
            return nil
        }
        let ids = parts.map(clipID)
        let deadline = waitingSentence.flatMap { $0.parts == ids ? $0.deadline : nil } ?? .now + sentencePatience
        waitingSentence = (ids, deadline)
        // Only recordings (a history entry): leave the strip's words in the queue.
        if ids.contains(where: { if case .speech = $0 { true } else { false } }) { renderSentence(parts) }
        return Task {
            let decoded = await loadRecordings(parts)
            while decoded, token == nextToken, joinedClip(parts) == nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard token == nextToken else { return }  // a newer tap wins
            if let clip = joinedClip(parts) {
                play(clip, token: token, tapTime: tapTime)
                return
            }
            let words = parts.map(\.words).filter { !$0.isEmpty }.joined(separator: " ")
            if !words.isEmpty {
                speak(words, tapTime: tapTime)
            } else if let clip = joinedClip(parts.filter { self.clip(for: $0) != nil }) {
                // No words at all: play the recordings that work.
                play(clip, token: token, tapTime: tapTime)
            }
        }
    }

    /// Gets a sentence ready before it's tapped. An empty one lets go of the last one's words.
    func prepareSentence(_ parts: [Part]) async {
        renderSentence(parts)
        await loadRecordings(parts)
    }

    private func play(_ clip: PCMClip, token: UInt64, tapTime: UInt64) {
        if engine.isReleased { engine.start() }
        wake()
        waitingSentence = nil
        stopLive()
        engine.sampler.trigger(clip, token: token)
        latency.track(token: token, tapTime: tapTime, sampler: engine.sampler, outputLatency: engine.outputLatency, cached: true)
        releaseWhenQuiet()
    }

    /// Hum stopped or went to the background: a sentence still waiting must not start later.
    private func forgetWaitingSentence() {
        waitingSentence = nil
        nextToken &+= 1
    }

    private func clipID(_ part: Part) -> ClipID {
        switch part {
        case .words(let text): .speech(key(for: text))
        case .recording(let id, _, _): .recording(id)
        }
    }

    private func clip(for part: Part) -> PCMClip? {
        switch part {
        case .words(let text): cache.memory(for: key(for: text))
        case .recording(let id, _, _): recordings.memory(for: id)
        }
    }

    /// The whole sentence as one clip, or nil if a part isn't in memory.
    func joinedClip(_ parts: [Part]) -> PCMClip? {
        guard let first = parts.first else { return nil }
        if parts.count == 1 { return clip(for: first) }
        let ids = parts.map(clipID)
        if let joined = joinedClips.memory(for: ids) { return joined }
        let clips = parts.compactMap(clip(for:))
        guard clips.count == parts.count else { return nil }
        let joined = PCMClip(joining: clips, gap: Self.partGap)
        joinedClips.insert(joined, for: ids)
        return joined
    }

    /// Returns false if a recording can't be decoded.
    @discardableResult
    private func loadRecordings(_ parts: [Part]) async -> Bool {
        var allDecoded = true
        for case .recording(let id, let data, _) in parts {
            await loadRecording(id: id, data: data)
            if recordings.memory(for: id) == nil { allDecoded = false }
        }
        return allDecoded
    }

    /// Renders a sentence's words right after phrases someone tapped, and drops the last sentence's.
    private func renderSentence(_ parts: [Part]) {
        var keys: [SpeechKey] = []
        for case .words(let text) in parts {
            let key = key(for: text)
            if !Self.isBlank(key), !keys.contains(key) { keys.append(key) }
        }
        let old = sentenceKeys.subtracting(keys)
        sentenceKeys = Set(keys)
        queue.removeAll { old.contains($0) && !tapped.contains($0) && !request.keys.contains($0) }
        let wanted = keys.filter { cache.memory(for: $0) == nil && $0 != rendering && !tapped.contains($0) }
        if !wanted.isEmpty {
            queue.removeAll(where: wanted.contains)
            queue.insert(contentsOf: wanted, at: queue.prefix(while: tapped.contains).count)
        }
        request.position = nil
        startDraining()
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

    /// Off in tests that never listen: each of their models would keep the speech service busy for nothing.
    @ObservationIgnored var preparesAhead = true

    /// Gets every phrase in `texts` ready ahead of time (current board first, then linked boards). The
    /// newest request goes before older ones, so the board on screen never waits for the last one's links.
    func prepare(_ texts: [String]) {
        guard preparesAhead else { return }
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

    /// Tapped phrases, the sentence strip and the board on screen always get a place in memory. Linked
    /// boards get what's left.
    private func mustKeep(_ key: SpeechKey) -> Bool {
        tapped.contains(key) || sentenceKeys.contains(key) || request.boardKeys.contains(key)
    }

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
