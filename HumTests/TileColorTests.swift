// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import HumConfig
import SwiftUI
import Testing
@testable import Hum

/// A tile is white until the parent chooses a color, and the color menu's choices can be told apart.
@MainActor
@Suite("Tile colors")
struct TileColorTests {
    static let choices: [TileFunction?] = [nil] + TileFunction.allCases

    @Test func aTileWithoutATypeIsWhite() {
        #expect(Theme.faceHex(function: nil, dark: false) == 0xFFFFFF)
    }

    @Test(arguments: [false, true])
    func everyChoiceHasItsOwnReadableColor(dark: Bool) {
        let faces = Self.choices.map { Theme.faceHex(function: $0, dark: dark) }
        #expect(Set(faces).count == faces.count)
        let ink: UInt32 = dark ? 0xEEF1F4 : 0x26303A
        for face in faces { #expect(Theme.contrast(face, ink) >= 4.5) }
    }

    /// The menu sets one color at a time, and an own color doesn't forget what the tile is for.
    @Test func choosingAColor() {
        var function: TileFunction? = .protest
        var custom = false
        let picker = TileColorPicker(function: Binding(get: { function }, set: { function = $0 }),
                                     usesCustomColor: Binding(get: { custom }, set: { custom = $0 }),
                                     customColor: .constant(.red))
        #expect(picker.choice == .function(.protest))
        picker.choose(.custom)
        #expect(picker.choice == .custom && function == .protest)
        picker.choose(.function(nil))
        #expect(picker.choice == .function(nil) && !custom && function == nil)
    }
}
