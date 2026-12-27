// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import AVFoundation

/// Owns the one `AVAudioEngine` that stays running while someone is using Hum.
///
/// Many AAC apps close and reopen the audio output between taps, which adds lag and a click. Hum
/// doesn't: the session is configured once and the engine keeps running. It is paused in the background
/// and once nobody has used Hum for a minute (`rest`), because playing silence uses battery and keeps a
/// Mac awake. It restarts right away after interruptions (calls, Siri) and route changes (headphones,
/// Bluetooth).
@MainActor
final class AudioEngine {
    let sampler = VoiceSampler()
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false
    /// While CarPlay is connected, Hum shares the car's speakers: other audio (the radio, music) dips
    /// while a phrase plays, and `release` gives the speakers back afterwards. CarPlay asks every app
    /// not to hold the audio while it's quiet.
    var sharesOutput = false { didSet { if isResting { needsSetup = true } } }
    /// True after `release`, until the next `start`.
    private(set) var isReleased = false
    /// True after `rest`, until the next `wake` or `start`.
    private(set) var isResting = false
    /// The session or the audio device changed while the engine was resting or released, so `wake` has
    /// to set both up again. System events never start such an engine: that would undo the pause.
    private var needsSetup = false
    /// Counts restarts (for the developer screen and tests).
    private(set) var restartCount = 0

    init() {
        let sampler = self.sampler
        // The render block runs on the real-time audio thread. It must stay nonisolated and allocation-free.
        let node = AVAudioSourceNode(format: AudioConstants.format) { @Sendable _, timestamp, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : mach_absolute_time()
            sampler.render(into: data, frameCount: Int(frameCount), hostTime: host)
            // Mono source: copy to any extra channels the node was given.
            for i in 1..<buffers.count {
                if let dst = buffers[i].mData { dst.copyMemory(from: data, byteCount: Int(frameCount) * MemoryLayout<Float>.size) }
            }
            return noErr
        }
        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: AudioConstants.format)
        observeSystemEvents()
    }

    // MARK: Lifecycle

    /// Configures the session (iOS) and starts the engine. Safe to call repeatedly.
    func start() {
        isReleased = false
        isResting = false
        if needsSetup {
            needsSetup = false
            reconnect()
        }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            // .playback: speech plays even with the ring/silent switch on silent. A child's voice is
            // not a notification sound.
            try session.setCategory(.playback, mode: .default, options: sharesOutput ? [.duckOthers] : [])
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            print("Hum audio: session setup failed: \(error)")
        }
        #endif
        guard !engine.isRunning else {
            isRunning = true
            return
        }
        do {
            engine.prepare()
            try engine.start()
            isRunning = true
        } catch {
            isRunning = false
            print("Hum audio: engine failed to start: \(error)")
        }
    }

    /// Background: stop rendering. We do not deactivate the session between taps, only here.
    func pause() {
        sampler.stopAll()
        engine.pause()
        isRunning = false
        isResting = false  // only `start` brings it back now, not a `wake`
    }

    /// Nobody has used Hum for a while: stop playing silence. The session stays Hum's, so `wake` is quick.
    func rest() {
        guard isRunning else { return }
        engine.pause()
        isRunning = false
        isResting = true
    }

    /// Starts a resting engine for the next sound. Only does the full setup if something changed meanwhile.
    func wake() {
        guard isResting else { return }
        if !needsSetup {
            do {
                try engine.start()
                isRunning = true
                isResting = false
                return
            } catch {
                print("Hum audio: engine failed to wake: \(error)")
            }
        }
        needsSetup = true
        start()
        if !isRunning { isResting = true }  // the next tap tries again
    }

    /// CarPlay only (see `sharesOutput`): stops the engine and lets other audio come back up. The next
    /// phrase starts it again, which takes a moment longer than a tap on the board.
    func release() {
        pause()
        isReleased = true
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    /// Rebuilds the connection and starts again (after a route change, reset or interruption).
    func restart() {
        restartCount += 1
        needsSetup = true
        start()
    }

    private func reconnect() {
        engine.stop()
        if let node = sourceNode {
            engine.connect(node, to: engine.mainMixerNode, format: AudioConstants.format)
        }
    }

    /// True if a system event should not touch the engine now. The next `wake` or `start` sets it up again.
    private func staysPaused() -> Bool {
        guard isResting || isReleased else { return false }
        needsSetup = true
        return true
    }

    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    /// Output latency after our samples leave the mixer (device + converter), in seconds.
    var outputLatency: TimeInterval {
        #if os(iOS)
        return AVAudioSession.sharedInstance().outputLatency
        #else
        return engine.outputNode.presentationLatency
        #endif
    }

    // MARK: System events

    private func observeSystemEvents() {
        let center = NotificationCenter.default
        // Engine-level change (both platforms): the hardware format or device changed.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.staysPaused() else { return }
                self.restart()
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, !self.staysPaused() else { return }
                if raw == AVAudioSession.InterruptionType.ended.rawValue { self.restart() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.engine.isRunning, !self.staysPaused() else { return }
                self.restart()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.staysPaused() else { return }
                self.restart()
            }
        })
        #endif
    }
}
