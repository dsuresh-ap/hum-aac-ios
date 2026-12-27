// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// A small, static tile for the welcome screen.
struct SampleKey: View {
    let symbol: String
    let label: String
    let function: TileFunction
    var size: CGFloat = 140

    var body: some View {
        KeyFace(symbol: symbol, label: label, function: function, size: size, pressed: false)
    }
}

/// A tile the parent can press during setup: it sinks onto its edge and speaks, like the real thing.
struct TryKey: View {
    let symbol: String
    let label: String
    let function: TileFunction
    var size: CGFloat = 120
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KeyFace(symbol: symbol, label: label, function: function, size: size, pressed: false)
        }
        .buttonStyle(KeyPressStyle(symbol: symbol, label: label, function: function, size: size))
        .accessibilityLabel(label)
        .accessibilityHint("Says the phrase")
    }
}

private struct KeyPressStyle: ButtonStyle {
    let symbol: String
    let label: String
    let function: TileFunction
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        KeyFace(symbol: symbol, label: label, function: function, size: size, pressed: configuration.isPressed)
            .animation(Theme.pressAnimation, value: configuration.isPressed)
    }
}

/// A soft key: a face over a darker edge. Pressed, the face sinks onto the edge.
private struct KeyFace: View {
    let symbol: String
    let label: String
    let function: TileFunction
    let size: CGFloat
    let pressed: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(symbol).font(.system(size: size * 0.32))
            Text(label).font(.system(size: max(13, size * 0.12), weight: .semibold, design: .rounded)).foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center).minimumScaleFactor(0.7).padding(.horizontal, 6)
        }
        .frame(width: size, height: size)
        .background(Theme.tileColor(function: function, hex: nil), in: .rect(cornerRadius: Theme.tileCorner, style: .continuous))
        .offset(y: pressed ? Theme.keyDepth : 0)
        .background(alignment: .bottom) {
            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                .fill(Theme.tileEdge(function: function, hex: nil))
                .offset(y: Theme.keyDepth)
        }
        .padding(.bottom, Theme.keyDepth)
    }
}
