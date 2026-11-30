// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One Kokoro voice, as listed in the bundled `kokoro-voices.json`.
nonisolated struct KokoroVoice: Decodable, Sendable, Identifiable, Hashable {
    /// Kokoro's own name, e.g. "af_heart".
    let id: String
    let name: String
    /// Kokoro's overall quality grade (hexgrad/Kokoro-82M VOICES.md), A best.
    let grade: String
    let language: String
    let gender: String

    /// What Hum stores as the voice identifier.
    var identifier: String { KokoroVoices.prefix + id }
    var isBritish: Bool { language == "en-GB" }
}

/// The Kokoro voices bundled in this build. They are an experiment: the model files are only in the
/// app when a developer has run `tools/voice-lab/coreml/export_app_bundle.py` before building, so
/// in every other build this list is empty and nothing changes.
nonisolated enum KokoroVoices {
    static let prefix = "hum.kokoro."

    static let all: [KokoroVoice] = {
        guard Bundle.main.url(forResource: "KokoroDecoder", withExtension: "mlmodelc") != nil,
              let url = Bundle.main.url(forResource: "kokoro-voices", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([KokoroVoice].self, from: data)) ?? []
    }()

    static func isKokoro(_ identifier: String) -> Bool { identifier.hasPrefix(prefix) }

    /// The bundled voice for `identifier`, or nil (not a Kokoro voice, or not in this build).
    static func voice(for identifier: String) -> KokoroVoice? {
        guard isKokoro(identifier) else { return nil }
        let id = identifier.dropFirst(prefix.count)
        return all.first { $0.id == id }
    }
}
