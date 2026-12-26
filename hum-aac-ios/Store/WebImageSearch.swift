// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The Google Images page for a tile's words. Hum only hands this address to the parent's own browser
/// and never loads it: the parent copies a picture there and pastes it into the tile editor.
nonisolated enum WebImageSearch {
    /// Asks Google for picture results with SafeSearch on. The short label finds better pictures than a
    /// whole phrase, so the phrase is only used when there is no label. Nil without any words.
    static func googleImagesURL(label: String, spokenText: String) -> URL? {
        let words = [label, spokenText]
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty }
        guard let words else { return nil }
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [.init(name: "q", value: words), .init(name: "udm", value: "2"),
                             .init(name: "safe", value: "active")]
        // URLComponents leaves "+" as it is, and a web form reads that as a space.
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url
    }
}
