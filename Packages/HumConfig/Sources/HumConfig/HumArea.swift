// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The part of a scene's photo that is one tile.
///
/// `x`, `y`, `width` and `height` are fractions of the photo (0 to 1, from its top left corner), so an area
/// stays on the same thing at every photo and screen size. They are always the box around the area,
/// whatever its shape: a shape that this version of Hum doesn't know works as that box.
public struct HumArea: Equatable, Sendable {
    /// Not an enum, so a file with a newer shape still opens.
    public struct Shape: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let box = Shape(rawValue: "box")
        public static let oval = Shape(rawValue: "oval")
    }

    /// The smallest width and height the format allows. (A size that is easy to tap is much bigger.)
    public static let minSize = 0.01

    public var shape: Shape
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var extra: [String: JSONValue]

    public init(shape: Shape = .box, x: Double, y: Double, width: Double, height: Double, extra: [String: JSONValue] = [:]) {
        self.shape = shape
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.extra = extra
    }

    /// True if the whole area is on the photo. Rounded numbers may go over the edge by a hair.
    public var isInsidePhoto: Bool {
        let slack = 0.001
        return x >= 0 && y >= 0 && width >= Self.minSize && height >= Self.minSize
            && x + width <= 1 + slack && y + height <= 1 + slack
    }

    /// Whether a point of the photo (as fractions) is in the area.
    public func contains(x px: Double, y py: Double) -> Bool {
        guard px >= x, py >= y, px <= x + width, py <= y + height else { return false }
        guard shape == .oval, width > 0, height > 0 else { return true }
        let dx = (px - (x + width / 2)) / (width / 2)
        let dy = (py - (y + height / 2)) / (height / 2)
        return dx * dx + dy * dy <= 1
    }
}

extension HumArea: Codable {
    static let knownKeys: Set<String> = ["shape", "x", "y", "width", "height"]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        shape = Shape(rawValue: try c.decodeIfPresent(String.self, forKey: AnyKey("shape")) ?? Shape.box.rawValue)
        x = try c.decode(Double.self, forKey: AnyKey("x"))
        y = try c.decode(Double.self, forKey: AnyKey("y"))
        width = try c.decode(Double.self, forKey: AnyKey("width"))
        height = try c.decode(Double.self, forKey: AnyKey("height"))
        extra = try c.unknownFields(excluding: Self.knownKeys)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encodeUnknownFields(extra)
        try c.encode(shape.rawValue, forKey: AnyKey("shape"))
        try c.encode(x, forKey: AnyKey("x"))
        try c.encode(y, forKey: AnyKey("y"))
        try c.encode(width, forKey: AnyKey("width"))
        try c.encode(height, forKey: AnyKey("height"))
    }
}
