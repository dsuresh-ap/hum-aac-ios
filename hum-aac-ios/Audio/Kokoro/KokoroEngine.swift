// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Accelerate
import AVFoundation
import CoreML

/// Renders a phrase with Kokoro-82M (Apache-2.0) on this device, ahead of time like `SpeechRenderer`.
///
/// Three Core ML models (see tools/voice-lab/coreml): durations, then pitch and energy, then the
/// decoder. Two steps run here between them: repeating each phoneme's features for its frames, and
/// the harmonic + noise source the decoder shapes into speech. The source is built in Double: its
/// phase reaches about 1e5 radians, which Float can't hold. The models run on the CPU: with
/// flexible lengths the decoder crashes the GPU, and float16 (needed for the Neural Engine) loses
/// too much accuracy.
actor KokoroEngine {
    static let shared = KokoroEngine()

    /// Finds a bundled file by name and extension. The app uses its bundle; the voice-lab tools pass a folder.
    private let resource: @Sendable (String, String) -> URL?

    init(resources: @escaping @Sendable (String, String) -> URL? = { Bundle.main.url(forResource: $0, withExtension: $1) }) {
        resource = resources
    }

    /// Reads everything from `directory` (compiled `.mlmodelc` models and the `kokoro-*` files).
    init(directory: URL) {
        self.init(resources: { name, ext in
            let url = directory.appendingPathComponent("\(name).\(ext)")
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        })
    }

    /// Part of every Kokoro clip's cache key: bump it when the same text would render differently.
    /// 2: phrases end with a full stop (`closed(_:)`). 3: CMUdict words and stretched words.
    /// (A leading space and a lead-in cut were tried on a family's 1,848 tiles and heard worse.)
    /// 4: words no lexicon has are guessed (`KokoroG2P`), not spelled out.
    nonisolated static let renderVersion = 4

    private struct Models { let duration: MLModel; let prosody: MLModel; let decoder: MLModel }
    private var models: Models?
    private var loadFailed = false
    private var vocab: [Unicode.Scalar: Int32] = [:]
    private var phonemizers: [Bool: KokoroPhonemizer] = [:]
    private var packs: [String: [Float]] = [:]

    private static let sampleRate = 24_000.0
    private static let upsample = 300  // F0 frames → samples
    private static let harmonics = 9
    private static let maxFrames = 1500  // the decoder's longest input: 37.5 s of speech
    private static let styleRows = 510
    /// Phonemes per piece of a long phrase. 200 take about 9 s, or 19 s at the slowest speed: well
    /// inside `maxFrames`. Unsplit, a phrase lost everything after `styleRows` phonemes (about 24 s).
    static let chunkLimit = 200

    /// Mono 48 kHz samples, trimmed. Empty if the models are missing or the phrase can't be rendered.
    /// A long phrase (a typed message, a read-out card) is rendered in pieces (`chunks`) and joined.
    /// - Parameters:
    ///   - rate: Hum's speed setting (0.5 is normal), mapped to Kokoro's speed.
    ///   - pitch: Hum's pitch setting, used as a multiplier on Kokoro's predicted F0.
    func render(_ text: String, voice: KokoroVoice, rate: Double, pitch: Double) -> [Float] {
        guard let models = loadModels(), let pack = pack(voice.id),
              let phonemizer = phonemizer(british: voice.isBritish) else { return [] }
        var audio: [Float] = []
        for chunk in Self.chunks(phonemizer.phonemes(for: text)) {
            // One failed piece fails the phrase: the system voice then says all of it.
            guard let piece = render(phonemes: Self.closed(chunk), models: models, pack: pack, rate: rate, pitch: pitch)
            else { return [] }
            audio += piece
        }
        return Self.to48k(audio)
    }

    /// Splits phonemes into pieces of at most `limit`, as Kokoro's own pipeline does: after the last
    /// sentence end that fits, else a clause mark, else a comma or dash, else a word gap. Pieces keep
    /// their marks, so each is rendered with its own pause.
    nonisolated static func chunks(_ phonemes: String, limit: Int = chunkLimit) -> [String] {
        var rest = Array(phonemes.unicodeScalars)[...]
        var out: [String] = []
        let tiers: [Set<Unicode.Scalar>] = [Set(".!?…".unicodeScalars), Set(":;".unicodeScalars),
                                            Set(",—".unicodeScalars), [" "]]
        func add(_ s: ArraySlice<Unicode.Scalar>) {
            let piece = String(String.UnicodeScalarView(s)).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { out.append(piece) }
        }
        while rest.count > limit {
            let window = rest.prefix(limit)
            let cut = tiers.lazy.compactMap { marks in window.lastIndex { marks.contains($0) } }.first
                .map { $0 + 1 } ?? window.endIndex  // no mark at all: cut at the limit
            add(rest[..<cut])
            rest = rest[cut...]
        }
        add(rest)
        return out
    }

    /// Raw 24 kHz audio for one piece, or nil if it can't be rendered.
    private func render(phonemes: String, models: Models, pack: [Float], rate: Double, pitch: Double) -> [Float]? {
        let ids: [Int32] = [0] + phonemes.unicodeScalars.compactMap { vocab[$0] }.prefix(Self.styleRows) + [0]
        guard ids.count > 2 else { return nil }
        let row = min(max(phonemes.unicodeScalars.count - 1, 0), Self.styleRows - 1)  // style by phoneme count
        let style = Self.array(Array(pack[(row * 256)..<(row * 256 + 256)]), [1, 256])
        let speed = Float(min(max(rate / 0.5, 0.5), 2))
        do {
            // 1. Durations and per-phoneme features.
            let out = try models.duration.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "input_ids": Self.intArray(ids, [1, ids.count]),
                "ref_s": style, "speed": Self.array([speed], [1])]))
            let duration = Self.floats(out, "duration"), d = Self.floats(out, "d"), tEn = Self.floats(out, "t_en")
            // 2. Each phoneme's features, repeated for its frames (torch.round is half to even).
            let tokens = ids.count
            let frameToken = duration.prefix(tokens).enumerated().flatMap { i, value in
                Array(repeating: i, count: max(Int(value.rounded(.toNearestOrEven)), 1))
            }
            let frames = frameToken.count
            guard frames <= Self.maxFrames else { return nil }
            var en = [Float](repeating: 0, count: 640 * frames), asr = [Float](repeating: 0, count: 512 * frames)
            for (f, k) in frameToken.enumerated() {
                for c in 0..<640 { en[c * frames + f] = d[k * 640 + c] }
                for c in 0..<512 { asr[c * frames + f] = tEn[c * tokens + k] }
            }
            // 3. Pitch and energy, two values per frame.
            let pro = try models.prosody.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "en": Self.array(en, [1, 640, frames]), "ref_s": style]))
            let f0 = Self.floats(pro, "F0").map { $0 * Float(pitch) }
            let energy = Self.floats(pro, "N")
            // 4. Source, then 5. audio.
            let source = Self.source(f0: f0)
            let dec = try models.decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "asr": Self.array(asr, [1, 512, frames]), "F0_curve": Self.array(f0, [1, f0.count]),
                "N": Self.array(energy, [1, energy.count]), "ref_s": style,
                "source": Self.array(source, [1, Self.harmonics, f0.count * Self.upsample])]))
            return Self.floats(dec, "audio")
        } catch {
            return nil
        }
    }

    // MARK: Loading (once, on first use; about 1.5 s)

    private func loadModels() -> Models? {
        if let models { return models }
        guard !loadFailed else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        func load(_ name: String) -> MLModel? {
            guard let url = resource(name, "mlmodelc") else { return nil }
            return try? MLModel(contentsOf: url, configuration: config)
        }
        guard let duration = load("KokoroDuration"), let prosody = load("KokoroProsody"), let decoder = load("KokoroDecoder"),
              let vocabURL = resource("kokoro-vocab", "json"),
              let vocabData = try? Data(contentsOf: vocabURL),
              let raw = try? JSONDecoder().decode([String: Int32].self, from: vocabData) else {
            loadFailed = true
            return nil
        }
        vocab = Dictionary(uniqueKeysWithValues: raw.compactMap { key, id in key.unicodeScalars.first.map { ($0, id) } })
        let loaded = Models(duration: duration, prosody: prosody, decoder: decoder)
        models = loaded
        return loaded
    }

    private func phonemizer(british: Bool) -> KokoroPhonemizer? {
        if let p = phonemizers[british] { return p }
        let p = KokoroPhonemizer(resources: resource, british: british)
        phonemizers[british] = p
        return p
    }

    /// 510 style vectors of 256 floats, one per phrase length.
    private func pack(_ id: String) -> [Float]? {
        if let p = packs[id] { return p }
        guard let url = resource("kokoro-voice-\(id)", "bin"),
              let data = try? Data(contentsOf: url), data.count == Self.styleRows * 256 * 4 else { return nil }
        let p = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        packs[id] = p
        return p
    }

    // MARK: Host steps

    /// Ends the phonemes with a full stop unless they already end with a pause mark. Without one,
    /// Kokoro rushes the last sound: the "ch" of "spinach" got 10 frames instead of 15 and was
    /// mostly lost. Most tiles ("spinach", "more juice") have no final punctuation.
    nonisolated static func closed(_ phonemes: String) -> String {
        guard let last = phonemes.unicodeScalars.last else { return phonemes }
        return ";:,.!?—…".unicodeScalars.contains(last) ? phonemes : phonemes + "."
    }

    /// Kokoro's sine source (tools/voice-lab/coreml/kokoro_split.py `make_source`): 9 harmonics of F0
    /// plus noise, [9, L]. Fixed seed, so a phrase always renders the same.
    nonisolated static func source(f0: [Float]) -> [Float] {
        let n = f0.count, length = n * upsample
        guard n > 0 else { return [] }
        // Cumulative phase at each F0 frame, one row per harmonic.
        var phaseAt = [Double](repeating: 0, count: n * harmonics)
        for h in 0..<harmonics {
            var sum = 0.0
            for i in 0..<n {
                let step = Double(f0[i]) * Double(h + 1) / sampleRate
                sum += step - step.rounded(.down)  // Python's % 1, also for negative F0
                phaseAt[h * n + i] = sum * 2 * .pi
            }
        }
        // Where each sample falls between two frames (the same for every harmonic).
        var lower = [Int](repeating: 0, count: length), weight = [Double](repeating: 0, count: length)
        var voiced = [Double](repeating: 0, count: length), noiseAmp = [Double](repeating: 0, count: length)
        for j in 0..<length {
            let pos = max((Double(j) + 0.5) / Double(upsample) - 0.5, 0)
            let i0 = Int(pos.rounded(.down))
            lower[j] = i0
            weight[j] = pos - Double(i0)
            let isVoiced = f0[j / upsample] > 10
            voiced[j] = isVoiced ? 0.1 : 0
            noiseAmp[j] = isVoiced ? 0.003 : 0.1 / 3
        }
        var out = [Float](repeating: 0, count: harmonics * length)
        var phase = [Double](repeating: 0, count: length), noise = [Double](repeating: 0, count: length)
        var rng = SplitMix(state: 1)
        var count = Int32(length)
        phaseAt.withUnsafeBufferPointer { p in
            for h in 0..<harmonics {
                let row = p.baseAddress! + h * n
                phase.withUnsafeMutableBufferPointer { ph in
                    for j in 0..<length {
                        let i0 = lower[j], i1 = min(i0 + 1, n - 1), w = weight[j]
                        ph[j] = (row[i0] * (1 - w) + row[i1] * w) * Double(upsample)
                    }
                    vvsin(ph.baseAddress!, ph.baseAddress!, &count)  // phases reach ~1e5 rad: Double
                }
                rng.fillGaussian(&noise)
                // out = sin(phase) * voiced + noise * noiseAmp
                vDSP.multiply(phase, voiced, result: &phase)
                vDSP.multiply(noise, noiseAmp, result: &noise)
                vDSP.add(phase, noise, result: &noise)
                out.withUnsafeMutableBufferPointer { o in
                    vDSP.convertElements(of: noise, to: &o[(h * length)..<((h + 1) * length)])
                }
            }
        }
        return out
    }

    private nonisolated static func to48k(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData else { return [] }
        samples.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return PCMClip.trimSilence(PCMClip.convert(buffer))
    }

    // MARK: Arrays (plain copies; MLShapedArray conversions cost ~90 ms a phrase)

    private nonisolated static func array(_ values: [Float], _ shape: [Int]) -> MLMultiArray {
        let m = try! MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        values.withUnsafeBytes { src in m.withUnsafeMutableBytes { dst, _ in dst.copyMemory(from: src) } }
        return m
    }

    private nonisolated static func intArray(_ values: [Int32], _ shape: [Int]) -> MLMultiArray {
        let m = try! MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
        values.withUnsafeBytes { src in m.withUnsafeMutableBytes { dst, _ in dst.copyMemory(from: src) } }
        return m
    }

    private nonisolated static func floats(_ provider: MLFeatureProvider, _ name: String) -> [Float] {
        guard let array = provider.featureValue(for: name)?.multiArrayValue else { return [] }
        let shape = array.shape.map(\.intValue)
        var contiguous = [Int](repeating: 1, count: shape.count)
        for i in stride(from: shape.count - 2, through: 0, by: -1) { contiguous[i] = contiguous[i + 1] * shape[i + 1] }
        guard array.dataType == .float32, array.strides.map(\.intValue) == contiguous else {
            return MLShapedArray<Float>(converting: array).scalars
        }
        return array.withUnsafeBufferPointer(ofType: Float.self) { Array($0.prefix(array.count)) }
    }
}

/// SplitMix64 with Box-Muller: a small seeded Gaussian source.
nonisolated struct SplitMix {
    var state: UInt64
    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (Double((z ^ (z >> 31)) >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func gaussian() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }

    /// Fills `out` with standard normal values: Box-Muller in pairs, vectorized.
    mutating func fillGaussian(_ out: inout [Double]) {
        let pairs = (out.count + 1) / 2
        guard pairs > 0 else { return }
        var u1 = [Double](repeating: 0, count: pairs), u2 = [Double](repeating: 0, count: pairs)
        for i in 0..<pairs { u1[i] = uniform(); u2[i] = uniform() * 2 * .pi }
        var n = Int32(pairs)
        var s = [Double](repeating: 0, count: pairs), c = [Double](repeating: 0, count: pairs)
        vvlog(&u1, u1, &n)
        vDSP.multiply(-2, u1, result: &u1)
        vvsqrt(&u1, u1, &n)                    // r = sqrt(-2 ln u1)
        vvsincos(&s, &c, u2, &n)
        vDSP.multiply(u1, c, result: &c)
        vDSP.multiply(u1, s, result: &s)
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<pairs {
                o[2 * i] = c[i]
                if 2 * i + 1 < o.count { o[2 * i + 1] = s[i] }
            }
        }
    }
}
