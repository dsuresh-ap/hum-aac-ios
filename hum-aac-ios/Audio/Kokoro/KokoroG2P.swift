// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Accelerate
import Foundation

/// Guesses how a word no lexicon has is said ("Glinda" → ɡlˈɪndə), so `KokoroPhonemizer` can say a
/// name instead of spelling it out. misaki asks espeak (GPL) here; Hum doesn't ship espeak.
///
/// A small character encoder-decoder trained on misaki's lexicons and CMUdict
/// (tools/voice-lab/coreml/g2p_train.py): a bidirectional GRU over the letters, a GRU decoder with
/// dot-product attention, greedy decoding. About a million weights, run here with Accelerate: a
/// word takes well under a millisecond.
nonisolated final class KokoroG2P: Sendable {
    private let letters: [Character: Int]
    private let phonemes: [String]
    private let e: Int, h: Int, d: Int
    private let weights: [String: [Float]]

    private static let bos = 1, eos = 2

    /// Loads `kokoro-g2p.json` and `kokoro-g2p.bin` through `resources`. Nil when they're not bundled.
    convenience init?(resources: (String, String) -> URL?) {
        guard let jsonURL = resources("kokoro-g2p", "json"), let binURL = resources("kokoro-g2p", "bin"),
              let json = try? Data(contentsOf: jsonURL), let bin = try? Data(contentsOf: binURL) else { return nil }
        self.init(json: json, weights: bin)
    }

    init?(json: Data, weights bin: Data) {
        struct Tensor: Decodable { let name: String; let shape: [Int]; let offset: Int }
        struct Header: Decodable { let letters: [String]; let phonemes: [String]; let sizes: [String: Int]; let tensors: [Tensor] }
        guard let header = try? JSONDecoder().decode(Header.self, from: json),
              let e = header.sizes["E"], let h = header.sizes["H"], let d = header.sizes["D"] else { return nil }
        let all = bin.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var weights: [String: [Float]] = [:]
        for t in header.tensors {
            let count = t.shape.reduce(1, *)
            guard t.offset + count <= all.count else { return nil }
            weights[t.name] = Array(all[t.offset..<(t.offset + count)])
        }
        var letters: [Character: Int] = [:]
        for (i, s) in header.letters.enumerated() where s.count == 1 { letters[s.first!] = i }
        self.letters = letters
        self.phonemes = header.phonemes
        self.weights = weights
        (self.e, self.h, self.d) = (e, h, d)
        guard Self.names.allSatisfy({ weights[$0] != nil }), let us = header.letters.firstIndex(of: "<us>"),
              let gb = header.letters.firstIndex(of: "<gb>") else { return nil }
        accents = (us, gb)
    }

    private let accents: (us: Int, gb: Int)

    private static let names = ["src.weight", "tgt.weight", "bridge.weight", "bridge.bias", "key.weight",
                                "mix.weight", "mix.bias", "out.weight", "out.bias"]
        + ["enc", "dec"].flatMap { g in ["weight_ih_l0", "weight_hh_l0", "bias_ih_l0", "bias_hh_l0"].map { "\(g).\($0)" } }
        + ["weight_ih_l0", "weight_hh_l0", "bias_ih_l0", "bias_hh_l0"].map { "enc.\($0)_reverse" }

    /// Phonemes for `word` (letters and apostrophes only), or nil.
    func guess(_ word: String, british: Bool) -> String? {
        var tokens = [british ? accents.gb : accents.us]
        for c in word.lowercased() {
            guard let i = letters[c] else { return nil }
            tokens.append(i)
        }
        guard tokens.count > 1 else { return nil }
        let w = weights
        let src = w["src.weight"]!, tgt = w["tgt.weight"]!
        func embed(_ table: [Float], _ i: Int) -> [Float] { Array(table[(i * e)..<((i + 1) * e)]) }

        // Encoder: both directions over the letters.
        let n = tokens.count
        var fwd = [[Float]](), bwd = [[Float]](repeating: [], count: n)
        var state = [Float](repeating: 0, count: h)
        for t in 0..<n { state = gru(embed(src, tokens[t]), state, "enc", "", h); fwd.append(state) }
        state = [Float](repeating: 0, count: h)
        for t in (0..<n).reversed() { state = gru(embed(src, tokens[t]), state, "enc", "_reverse", h); bwd[t] = state }
        let encoded = (0..<n).map { fwd[$0] + bwd[$0] }
        let keys = encoded.map { Self.matVec(w["key.weight"]!, $0, rows: d) }
        var hidden = Self.matVec(w["bridge.weight"]!, fwd[n - 1] + bwd[0], rows: d, bias: w["bridge.bias"]!).map(tanhf)

        // Decoder, one phoneme at a time.
        var out = "", prev = Self.bos
        for _ in 0..<min(40, 2 * n + 10) {
            hidden = gru(embed(tgt, prev), hidden, "dec", "", d)
            var scores = keys.map { vDSP.dot(hidden, $0) }
            let top = scores.max() ?? 0
            scores = scores.map { expf($0 - top) }
            let total = scores.reduce(0, +)
            var context = [Float](repeating: 0, count: 2 * h)
            for (t, s) in scores.enumerated() { vDSP.add(multiplication: (encoded[t], s / total), context, result: &context) }
            let mixed = Self.matVec(w["mix.weight"]!, hidden + context, rows: d, bias: w["mix.bias"]!).map(tanhf)
            let logits = Self.matVec(w["out.weight"]!, mixed, rows: phonemes.count, bias: w["out.bias"]!)
            guard let next = logits.indices.max(by: { logits[$0] < logits[$1] }), next != Self.eos else { break }
            if next > Self.eos { out += phonemes[next] }
            prev = next
        }
        return out.isEmpty ? nil : out
    }

    /// PyTorch's GRU cell (gates in the order r, z, n).
    private func gru(_ x: [Float], _ state: [Float], _ layer: String, _ suffix: String, _ size: Int) -> [Float] {
        let w = weights
        let gi = Self.matVec(w["\(layer).weight_ih_l0\(suffix)"]!, x, rows: 3 * size, bias: w["\(layer).bias_ih_l0\(suffix)"]!)
        let gh = Self.matVec(w["\(layer).weight_hh_l0\(suffix)"]!, state, rows: 3 * size, bias: w["\(layer).bias_hh_l0\(suffix)"]!)
        var next = [Float](repeating: 0, count: size)
        for k in 0..<size {
            let r = 1 / (1 + expf(-(gi[k] + gh[k])))
            let z = 1 / (1 + expf(-(gi[size + k] + gh[size + k])))
            let candidate = tanhf(gi[2 * size + k] + r * gh[2 * size + k])
            next[k] = (1 - z) * candidate + z * state[k]
        }
        return next
    }

    /// `matrix` (rows × x.count, row-major) times `x`, plus `bias`.
    private static func matVec(_ matrix: [Float], _ x: [Float], rows: Int, bias: [Float]? = nil) -> [Float] {
        var y = [Float](repeating: 0, count: rows)
        vDSP_mmul(matrix, 1, x, 1, &y, 1, vDSP_Length(rows), 1, vDSP_Length(x.count))
        if let bias { vDSP.add(y, bias, result: &y) }
        return y
    }
}
