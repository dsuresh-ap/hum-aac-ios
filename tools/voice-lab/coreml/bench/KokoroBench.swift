// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

// Renders the test phrases with the three Kokoro Core ML stages and times each step, on a Mac or
// (built for the simulator, run with `simctl spawn`) an iOS simulator. Also does the two host steps
// the app will need: duration alignment and the harmonic + noise source. Writes float32 WAVs.
//
//   KokoroBench WORK [--variant fp32] [--units cpu|gpu|ane|all] [--runs 5] [--voice af_heart]
//                    [--no-noise] [--out DIR]
//
// --no-noise renders without the random source noise, so the audio can be compared exactly with
// parity.py --swift DIR.

import CoreML
import Foundation

let sampleRate = 24000, upsample = 300, harmonics = 9

struct Phrase: Decodable { let text: String; let phonemes: String; let ids: [Int32] }

var options: [String: String] = [:]
var flags: Set<String> = []
var positional: [String] = []
var argv = CommandLine.arguments.dropFirst().makeIterator()
while let a = argv.next() {
    if a == "--no-noise" { flags.insert(a) } else if a.hasPrefix("--") { options[a] = argv.next() } else { positional.append(a) }
}
guard let workPath = positional.first else {
    print("usage: KokoroBench WORK [--variant fp32] [--units cpu|gpu|ane|all] [--runs 5] [--voice af_heart] [--no-noise] [--out DIR]")
    exit(2)
}
let work = URL(fileURLWithPath: (workPath as NSString).expandingTildeInPath)
let variant = options["--variant"] ?? "fp32"
let unitsName = options["--units"] ?? "cpu"
let runs = Int(options["--runs"] ?? "5") ?? 5
let voiceName = options["--voice"] ?? "af_heart"
let addNoise = !flags.contains("--no-noise")
let outDir = URL(fileURLWithPath: options["--out"] ?? work.appendingPathComponent("out/swift").path)

// MARK: - Helpers

func seconds(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}

// Plain memcpy in and out. MLShapedArray conversions cost ~90 ms per phrase here.
func multiArray(_ values: [Float], _ shape: [Int]) -> MLMultiArray {
    let m = try! MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
    values.withUnsafeBytes { src in m.withUnsafeMutableBytes { dst, _ in dst.copyMemory(from: src) } }
    return m
}

func floats(_ array: MLMultiArray) -> [Float] {
    let shape = array.shape.map(\.intValue)
    var contiguous = [Int](repeating: 1, count: shape.count)
    for i in stride(from: shape.count - 2, through: 0, by: -1) { contiguous[i] = contiguous[i + 1] * shape[i + 1] }
    guard array.dataType == .float32, array.strides.map(\.intValue) == contiguous else {
        return MLShapedArray<Float>(converting: array).scalars
    }
    return array.withUnsafeBufferPointer(ofType: Float.self) { Array($0.prefix(array.count)) }
}

/// SplitMix64 + Box-Muller: a small seeded Gaussian source (the app can use any RNG).
struct Gaussian {
    var state: UInt64
    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (Double((z ^ (z >> 31)) >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func next() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
}

/// Kokoro's sine source (see kokoro_split.make_source), in Double: the phase reaches ~1e5 radians.
func makeSource(f0: [Float], noise: Bool, seed: UInt64) -> [Float] {
    let n = f0.count, length = n * upsample
    var rng = Gaussian(state: seed)
    var phaseAt = [Double](repeating: 0, count: n * harmonics)  // cumulative phase per frame
    var sum = [Double](repeating: 0, count: harmonics)
    for i in 0..<n {
        for h in 0..<harmonics {
            let step = Double(f0[i]) * Double(h + 1) / Double(sampleRate)
            sum[h] += step - step.rounded(.down)  // Python's % 1, also for negative F0
            phaseAt[i * harmonics + h] = sum[h] * 2 * .pi
        }
    }
    var out = [Float](repeating: 0, count: harmonics * length)  // [9, L]
    for j in 0..<length {
        let pos = max((Double(j) + 0.5) / Double(upsample) - 0.5, 0)
        let i0 = Int(pos.rounded(.down)), i1 = min(i0 + 1, n - 1), w = pos - Double(i0)
        let voiced = f0[j / upsample] > 10
        let amp = voiced ? 0.003 : 0.1 / 3
        for h in 0..<harmonics {
            let phase = (phaseAt[i0 * harmonics + h] * (1 - w) + phaseAt[i1 * harmonics + h] * w) * Double(upsample)
            var v = voiced ? sin(phase) * 0.1 : 0
            if noise { v += amp * rng.next() }
            out[h * length + j] = Float(v)
        }
    }
    return out
}

func writeWav(_ samples: [Float], to url: URL) throws {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 4))
    d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(3); u16(1)  // IEEE float, mono
    u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 4)); u16(4); u16(32)
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 4))
    samples.withUnsafeBytes { d.append(contentsOf: $0) }
    try d.write(to: url)
}

// MARK: - Load

let config = MLModelConfiguration()
config.computeUnits = ["cpu": .cpuOnly, "gpu": .cpuAndGPU, "ane": .cpuAndNeuralEngine, "all": .all][unitsName] ?? .cpuOnly

var models: [String: MLModel] = [:]
var bytesOnDisk = 0
for name in ["KokoroDuration", "KokoroProsody", "KokoroDecoder"] {
    let package = work.appendingPathComponent("coreml/\(variant)/\(name).mlpackage")
    var compiled = package
    let compile = try seconds { compiled = try MLModel.compileModel(at: package) }
    let load = try seconds { models[name] = try MLModel(contentsOf: compiled, configuration: config) }
    if let e = FileManager.default.enumerator(at: compiled, includingPropertiesForKeys: [.fileSizeKey]) {
        for case let f as URL in e { bytesOnDisk += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    }
    print(String(format: "%@: compile %.2f s, load %.2f s", name, compile, load))
}
print(String(format: "compiled size %.1f MB, variant %@, units %@", Double(bytesOnDisk) / 1e6, variant, unitsName))

let phrases = try JSONDecoder().decode([String: Phrase].self, from: Data(contentsOf: work.appendingPathComponent("coreml/phrases.json")))
let pack: [Float] = try Data(contentsOf: work.appendingPathComponent("coreml/voices/\(voiceName).bin")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// MARK: - Render

struct Timing { var duration = 0.0, align = 0.0, prosody = 0.0, source = 0.0, decoder = 0.0
    var total: Double { duration + align + prosody + source + decoder } }

func render(_ p: Phrase) throws -> ([Float], Int, Timing) {
    var t = Timing()
    let T = p.ids.count
    let row = p.phonemes.count - 1  // style vector by phoneme count, as KPipeline does
    let refS = multiArray(Array(pack[(row * 256)..<(row * 256 + 256)]), [1, 256])

    var out: MLFeatureProvider!
    t.duration = try seconds {
        out = try models["KokoroDuration"]!.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLMultiArray(MLShapedArray<Int32>(scalars: p.ids, shape: [1, T])),
            "ref_s": refS, "speed": multiArray([1], [1])]))
    }
    var en: [Float] = [], asr: [Float] = [], frames = 0
    t.align = seconds {
        let dur = floats(out.featureValue(for: "duration")!.multiArrayValue!)
        let d = floats(out.featureValue(for: "d")!.multiArrayValue!)        // [1, T, 640]
        let tEn = floats(out.featureValue(for: "t_en")!.multiArrayValue!)   // [1, 512, T]
        let counts = dur.map { max(Int($0.rounded(.toNearestOrEven)), 1) }  // = torch.round
        let token = counts.enumerated().flatMap { Array(repeating: $0.offset, count: $0.element) }
        frames = token.count
        en = [Float](repeating: 0, count: 640 * frames)
        asr = [Float](repeating: 0, count: 512 * frames)
        for (f, k) in token.enumerated() {
            for c in 0..<640 { en[c * frames + f] = d[k * 640 + c] }
            for c in 0..<512 { asr[c * frames + f] = tEn[c * T + k] }
        }
    }
    var f0: [Float] = [], energy: [Float] = []
    t.prosody = try seconds {
        let o = try models["KokoroProsody"]!.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "en": multiArray(en, [1, 640, frames]), "ref_s": refS]))
        f0 = floats(o.featureValue(for: "F0")!.multiArrayValue!)
        energy = floats(o.featureValue(for: "N")!.multiArrayValue!)
    }
    var source: [Float] = []
    t.source = seconds { source = makeSource(f0: f0, noise: addNoise, seed: 1) }
    var audio: [Float] = []
    var decoderInput: MLFeatureProvider!
    t.align += try seconds {  // input copies count as host work
        decoderInput = try MLDictionaryFeatureProvider(dictionary: [
            "asr": multiArray(asr, [1, 512, frames]), "F0_curve": multiArray(f0, [1, f0.count]),
            "N": multiArray(energy, [1, energy.count]), "ref_s": refS,
            "source": multiArray(source, [1, harmonics, source.count / harmonics])])
    }
    var decoded: MLFeatureProvider!
    t.decoder = try seconds { decoded = try models["KokoroDecoder"]!.prediction(from: decoderInput) }
    t.align += seconds { audio = floats(decoded.featureValue(for: "audio")!.multiArrayValue!) }
    return (audio, frames, t)
}

let order = ["no_thank_you", "infinity", "ducks"]
var rtfs: [Double] = []
for key in order {
    guard let p = phrases[key] else { continue }
    var (audio, frames, _) = try render(p)  // warm-up run
    var timings: [Timing] = []
    for _ in 0..<runs { let r = try render(p); audio = r.0; frames = r.1; timings.append(r.2) }
    timings.sort { $0.total < $1.total }
    let m = timings[timings.count / 2]  // median run
    let audioSeconds = Double(audio.count) / Double(sampleRate)
    rtfs.append(m.total / audioSeconds)
    print(String(format: "%@ frames %d, %.2f s audio | median of %d: total %.0f ms (RTF %.3f) = duration %.0f + host copies/align %.1f + prosody %.0f + source %.0f + decoder %.0f ms",
                 key, frames, audioSeconds, runs, m.total * 1000, m.total / audioSeconds,
                 m.duration * 1000, m.align * 1000, m.prosody * 1000, m.source * 1000, m.decoder * 1000))
    let suffix = addNoise ? "" : "_nonoise"
    try writeWav(audio, to: outDir.appendingPathComponent("\(key)_\(voiceName)_\(variant)\(suffix).wav"))
}
print(String(format: "mean RTF %.3f", rtfs.reduce(0, +) / Double(max(rtfs.count, 1))))
