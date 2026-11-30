// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

// Renders phrases with the app's own Kokoro code (compiled together with
// hum-aac-ios/Audio/Kokoro/*.swift and PCMClip.swift), so the voice lab hears exactly what Hum says.
// assess_tiles.py builds and runs this; see the README there.
//
//   RenderTiles RESOURCES PHRASES VOICE OUT
//
// RESOURCES: compiled models (*.mlmodelc) and the kokoro-* files. PHRASES: one phrase per line.
// Writes OUT/<n>.wav (48 kHz float32, as cached by Hum) and OUT/render.tsv.

import Foundation

let args = CommandLine.arguments
guard args.count == 5 else {
    print("usage: RenderTiles RESOURCES PHRASES VOICE OUT")
    exit(2)
}
let resources = URL(fileURLWithPath: args[1])
let phrases = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n").map(String.init)
let voices = try JSONDecoder().decode([KokoroVoice].self, from: Data(contentsOf: resources.appendingPathComponent("kokoro-voices.json")))
guard let voice = voices.first(where: { $0.id == args[3] }) else { print("unknown voice \(args[3])"); exit(2) }
let out = URL(fileURLWithPath: args[4])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let engine = KokoroEngine(directory: resources)
let phonemizer = KokoroPhonemizer(resources: { name, ext in
    let url = resources.appendingPathComponent("\(name).\(ext)")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}, british: voice.isBritish)!

func writeWav(_ samples: [Float], rate: Int, to url: URL) throws {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 4))
    d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(3); u16(1)
    u32(UInt32(rate)); u32(UInt32(rate * 4)); u16(4); u16(32)
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 4))
    samples.withUnsafeBytes { d.append(contentsOf: $0) }
    try d.write(to: url)
}

var tsv = "index\ttext\tphonemes\tspelled\tseconds\trender_ms\n"
for (i, text) in phrases.enumerated() {
    let start = DispatchTime.now().uptimeNanoseconds
    let samples = await engine.render(text, voice: voice, rate: 0.5, pitch: 1)
    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    try writeWav(samples, rate: 48_000, to: out.appendingPathComponent("\(i).wav"))
    let phonemes = KokoroEngine.closed(phonemizer.phonemes(for: text))
    let spelled = phonemizer.spelledWords(in: text).joined(separator: ",")
    let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ") }
    tsv += "\(i)\t\(clean(text))\t\(clean(phonemes))\t\(spelled)\t\(String(format: "%.2f", Double(samples.count) / 48_000))\t\(Int(ms))\n"
    if i % 20 == 0 { print("rendered \(i + 1)/\(phrases.count)") }
}
try tsv.write(to: out.appendingPathComponent("render.tsv"), atomically: true, encoding: .utf8)
print("done: \(phrases.count) phrases in \(out.path)")
