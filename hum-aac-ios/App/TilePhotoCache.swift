// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CoreGraphics
import os

/// Decoded tile photos by tile ID, so showing a board again doesn't decode them again.
@MainActor
final class TilePhotoCache {
    /// A decoded photo and the file it came from. Comparing the file is quick, and it can't go stale the
    /// way a date or a byte count can (undo, sync and SVG conversion change photos too).
    private final class CachedImage {
        let data: Data
        let image: CGImage
        init(data: Data, image: CGImage) { self.data = data; self.image = image }
    }

    /// A photo takes about 1 MB once decoded, and a big setup has thousands. Keep at most an eighth of
    /// the device's memory, never more than 512 MB; the system also empties this cache when memory is low.
    private let cache: NSCache<NSUUID, CachedImage> = {
        let cache = NSCache<NSUUID, CachedImage>()
        cache.totalCostLimit = Int(min(ProcessInfo.processInfo.physicalMemory / 8, 512 << 20))
        return cache
    }()

    /// Each tile's photo at display size, in the same order (nil: no photo). Decodes only new ones.
    func images(for tiles: [Tile]) -> [CGImage?] {
        var images = [CGImage?](repeating: nil, count: tiles.count)
        var missing: [(index: Int, data: Data)] = []
        for (i, tile) in tiles.enumerated() {
            guard let data = tile.imageData else { continue }
            if let cached = cache.object(forKey: tile.id as NSUUID), cached.data == data {
                images[i] = cached.image
            } else {
                missing.append((i, data))
            }
        }
        for (item, decoded) in zip(missing, Self.decode(missing.map(\.data))) {
            var image = decoded
            #if os(macOS)
            // An SVG still waiting to be converted (see `ImportService.renderImportedSVGs`).
            if image == nil, ImageProcessing.isSVG(item.data) { image = ImageProcessing.rasterizeSVG(item.data) }
            #endif
            guard let image else { continue }
            images[item.index] = image
            cache.setObject(CachedImage(data: item.data, image: image), forKey: tiles[item.index].id as NSUUID,
                            cost: image.bytesPerRow * image.height + item.data.count)
        }
        return images
    }

    /// The photo of a photo scene, big enough to fill the screen. Nil if it can't be read.
    func scenePhoto(for board: Board) -> CGImage? {
        guard let data = board.photoData else { return nil }
        if let cached = cache.object(forKey: board.id as NSUUID), cached.data == data { return cached.image }
        guard let image = ImageProcessing.thumbnail(data, maxPixels: ImageProcessing.maxScenePixelSize) else { return nil }
        cache.setObject(CachedImage(data: data, image: image), forKey: board.id as NSUUID,
                        cost: image.bytesPerRow * image.height + data.count)
        return image
    }

    /// Decodes photos (≤ 512 px) on all cores at once, and waits: a board shows with all its pictures.
    private nonisolated static func decode(_ photos: [Data]) -> [CGImage?] {
        let images = OSAllocatedUnfairLock(initialState: [CGImage?](repeating: nil, count: photos.count))
        DispatchQueue.concurrentPerform(iterations: photos.count) { i in
            let image = ImageProcessing.thumbnail(photos[i], maxPixels: 512)
            images.withLock { $0[i] = image }
        }
        return images.withLock { $0 }
    }
}
