// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// One menu for a tile's color: plain, a color for what the tile is for, or the parent's own.
/// Every choice shows its color next to its words.
struct TileColorPicker: View {
    @Binding var function: TileFunction?
    @Binding var usesCustomColor: Bool
    @Binding var customColor: Color
    @Environment(\.colorScheme) private var colorScheme

    enum Choice: Hashable { case function(TileFunction?), custom }

    var body: some View {
        Picker("Tile color", selection: Binding(get: { choice }, set: { choose($0) })) {
            option("Plain", nil)
            option("Asking for something", .request)
            option("Saying no / stop", .protest)
            option("Body & feelings", .regulation)
            option("Hello, bye, together", .connection)
            option("Sharing what they notice", .comment)
            option("Something else", .other)
            Divider()
            Label("My own color", systemImage: "paintpalette").tag(Choice.custom)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("tileEditor.color")
        if usesCustomColor {
            ColorPicker("Choose my own color", selection: $customColor, supportsOpacity: false)
        }
    }

    var choice: Choice { usesCustomColor ? .custom : .function(function) }

    /// An own color keeps what the tile is for: Hum files carry it too.
    func choose(_ choice: Choice) {
        switch choice {
        case .function(let chosen):
            function = chosen
            usesCustomColor = false
        case .custom:
            usesCustomColor = true
        }
    }

    private func option(_ title: LocalizedStringKey, _ function: TileFunction?) -> some View {
        Label {
            Text(title)
        } icon: {
            Self.swatch(Theme.faceHex(function: function, dark: colorScheme == .dark), dark: colorScheme == .dark)
        }
        .tag(Choice.function(function))
    }

    /// A filled circle with a thin line around it, so white shows on a white menu. It's a picture because
    /// system menus don't draw SwiftUI shapes, and they paint plain symbols in one color.
    private static func swatch(_ hex: UInt32, dark: Bool) -> Image {
        let points: CGFloat = 20, scale: CGFloat = 3
        let pixels = Int(points * scale)
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Image(systemName: "circle") }
        let circle = CGRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: scale, dy: scale)
        context.setFillColor(CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                                     blue: CGFloat(hex & 0xFF) / 255, alpha: 1))
        context.fillEllipse(in: circle)
        let line: CGFloat = dark ? 1 : 0
        context.setStrokeColor(CGColor(srgbRed: line, green: line, blue: line, alpha: 0.4))
        context.setLineWidth(scale)
        context.strokeEllipse(in: circle)
        guard let image = context.makeImage() else { return Image(systemName: "circle") }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: image, scale: scale, orientation: .up).withRenderingMode(.alwaysOriginal))
        #else
        return Image(nsImage: NSImage(cgImage: image, size: NSSize(width: points, height: points)))
        #endif
    }
}
