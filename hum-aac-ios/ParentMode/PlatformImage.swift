// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoreGraphics

enum PlatformImage {
    /// Decoded previews for the editor's tiles. The key is the picture's own bytes, compared in full, so a
    /// changed (or undone) picture can never show an old preview.
    static let thumbnails: NSCache<NSData, CGImage> = {
        let cache = NSCache<NSData, CGImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// `thumbnail(_:)`, decoded once: the editor redraws every tile for small changes.
    static func cachedThumbnail(_ data: Data) -> CGImage? {
        let key = data as NSData
        if let image = thumbnails.object(forKey: key) { return image }
        guard let image = thumbnail(data) else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Small decoded preview for edit mode.
    static func thumbnail(_ data: Data, maxPixels: Int = 400) -> CGImage? {
        #if os(macOS)
        // An SVG still waiting to be converted (see `ImportService.renderImportedSVGs`).
        if ImageProcessing.isSVG(data) { return ImageProcessing.rasterizeSVG(data) }
        #endif
        return ImageProcessing.thumbnail(data, maxPixels: maxPixels)
    }
}
