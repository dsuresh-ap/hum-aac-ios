// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import CoreGraphics
import HumConfig

/// What a parent's drag on a scene's photo does: draw a new part, or move or resize the selected one.
/// All points are on the screen, in the same space as `photo`, the place of the photo.
nonisolated enum SceneEditing {
    /// The smallest side that is easy to tap (what Apple recommends).
    static let easyTap: CGFloat = 44
    /// The smallest side a part can be resized to.
    static let minimumSide: CGFloat = 24
    /// A shorter drag is a tap.
    static let tapSlop: CGFloat = 8
    /// The handles sit this far outside the part, so a small part can still be dragged by its middle.
    static let handleOutset: CGFloat = 8
    static let handleReach: CGFloat = 22

    enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }
    enum Action: Equatable { case draw, move, resize(Corner) }

    static func handle(_ corner: Corner, of rect: CGRect) -> CGPoint {
        let out = rect.insetBy(dx: -handleOutset, dy: -handleOutset)
        return switch corner {
        case .topLeft: CGPoint(x: out.minX, y: out.minY)
        case .topRight: CGPoint(x: out.maxX, y: out.minY)
        case .bottomLeft: CGPoint(x: out.minX, y: out.maxY)
        case .bottomRight: CGPoint(x: out.maxX, y: out.maxY)
        }
    }

    /// Only the selected part moves, so a parent can draw a small part on top of a big one.
    static func action(at start: CGPoint, selected: CGRect?) -> Action {
        guard let selected else { return .draw }
        let near = Corner.allCases.map { ($0, distance(start, handle($0, of: selected))) }.min { $0.1 < $1.1 }
        if let near, near.1 <= handleReach { return .resize(near.0) }
        return selected.contains(start) ? .move : .draw
    }

    static func isTap(from start: CGPoint, to end: CGPoint) -> Bool { distance(start, end) < tapSlop }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// A new part between two points, kept on the photo. Nil when it's too thin to be meant.
    static func drawn(from start: CGPoint, to end: CGPoint, in photo: CGRect) -> CGRect? {
        let (a, b) = (clamp(start, to: photo), clamp(end, to: photo))
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return rect.width >= tapSlop && rect.height >= tapSlop ? rect : nil
    }

    /// Moved, but never off the photo.
    static func moved(_ rect: CGRect, by offset: CGSize, in photo: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX + offset.width, photo.minX), max(photo.maxX - rect.width, photo.minX)),
               y: min(max(rect.minY + offset.height, photo.minY), max(photo.maxY - rect.height, photo.minY)),
               width: rect.width, height: rect.height)
    }

    /// One corner moves and the opposite one stays.
    static func resized(_ rect: CGRect, _ corner: Corner, by offset: CGSize, in photo: CGRect) -> CGRect {
        var (left, right, top, bottom) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
        // A part that is already smaller (from a file) can keep its size.
        let (minWidth, minHeight) = (min(minimumSide, rect.width), min(minimumSide, rect.height))
        if corner == .topLeft || corner == .bottomLeft {
            left = max(min(left + offset.width, right - minWidth), photo.minX)
        } else {
            right = min(max(right + offset.width, left + minWidth), photo.maxX)
        }
        if corner == .topLeft || corner == .topRight {
            top = max(min(top + offset.height, bottom - minHeight), photo.minY)
        } else {
            bottom = min(max(bottom + offset.height, top + minHeight), photo.maxY)
        }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// A place on the screen as fractions of the photo.
    static func area(_ rect: CGRect, in photo: CGRect, shape: HumArea.Shape, extra: [String: JSONValue] = [:]) -> HumArea {
        guard photo.width > 0, photo.height > 0 else { return middle(shape) }
        func rounded(_ value: CGFloat) -> Double { (Double(min(max(value, 0), 1)) * 10_000).rounded() / 10_000 }
        let x = min(rounded((rect.minX - photo.minX) / photo.width), 1 - HumArea.minSize)
        let y = min(rounded((rect.minY - photo.minY) / photo.height), 1 - HumArea.minSize)
        return HumArea(shape: shape, x: x, y: y,
                       width: min(max(rounded(rect.width / photo.width), HumArea.minSize), 1 - x),
                       height: min(max(rounded(rect.height / photo.height), HumArea.minSize), 1 - y), extra: extra)
    }

    /// Where a part starts when the parent didn't draw it.
    static func middle(_ shape: HumArea.Shape) -> HumArea {
        HumArea(shape: shape, x: 0.35, y: 0.35, width: 0.3, height: 0.3)
    }

    /// A little to the side, so a copy doesn't hide the original.
    static func nudged(_ area: HumArea) -> HumArea {
        var copy = area
        let step = 0.05
        copy.x = area.x + area.width + step <= 1 ? area.x + step : max(area.x - step, 0)
        copy.y = area.y + area.height + step <= 1 ? area.y + step : max(area.y - step, 0)
        return copy
    }

    /// Ways to change a part without a drag (VoiceOver, Switch Control).
    enum Step: CaseIterable { case bigger, smaller, left, right, up, down }

    /// One step: a twentieth of the photo. The part stays on the photo.
    static func stepped(_ area: HumArea, _ step: Step) -> HumArea {
        var new = area
        let size = 0.05
        switch step {
        case .left: new.x -= size
        case .right: new.x += size
        case .up: new.y -= size
        case .down: new.y += size
        case .bigger, .smaller:
            let change = step == .bigger ? size : -size
            new.width = min(max(area.width + change, min(size, area.width)), 1)
            new.height = min(max(area.height + change, min(size, area.height)), 1)
            new.x -= (new.width - area.width) / 2
            new.y -= (new.height - area.height) / 2
        }
        new.x = min(max(new.x, 0), 1 - new.width)
        new.y = min(max(new.y, 0), 1 - new.height)
        return new
    }

    /// The part a tap selects: the smallest one there, like on the child's screen.
    static func part<ID>(at point: CGPoint, in photo: CGRect, of parts: [(id: ID, area: HumArea)]) -> ID? {
        guard photo.width > 0, photo.height > 0 else { return nil }
        let (x, y) = ((point.x - photo.minX) / photo.width, (point.y - photo.minY) / photo.height)
        return parts.filter { $0.area.contains(x: x, y: y) }
            .min { $0.area.width * $0.area.height < $1.area.width * $1.area.height }?.id
    }

    /// True if the part is too small to tap easily on a screen with this much room for the photo.
    static func isHardToTap(_ area: HumArea, photo: CGSize, in space: CGSize) -> Bool {
        guard space != .zero else { return false }
        let rect = SceneMetrics.rect(of: area, in: SceneMetrics.photoRect(photo, in: space))
        return min(rect.width, rect.height) < easyTap
    }

    private static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
    }
}
