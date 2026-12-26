// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import Hum

/// The address the tile editor opens in the parent's browser (nothing is loaded in tests).
@Suite("Web image search")
struct WebImageSearchTests {
    private func items(_ label: String, _ phrase: String) throws -> [String: String] {
        let url = try #require(WebImageSearch.googleImagesURL(label: label, spokenText: phrase))
        #expect(url.scheme == "https" && url.host() == "www.google.com" && url.path() == "/search")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
    }

    @Test func searchesPicturesForTheLabelWithSafeSearch() throws {
        #expect(try items("  red\n apple ", "I want a red apple!") == ["q": "red apple", "udm": "2", "safe": "active"])
    }

    @Test func usesThePhraseWithoutALabel() throws {
        #expect(try items(" ", "to infinity and beyond!")["q"] == "to infinity and beyond!")
    }

    @Test func needsWords() {
        #expect(WebImageSearch.googleImagesURL(label: "", spokenText: " \n") == nil)
    }

    /// The tile's words can't add or change other parts of the address.
    @Test func wordsStayInsideTheQuery() throws {
        #expect(try items("mac & cheese&safe=off#x", "")["q"] == "mac & cheese&safe=off#x")
        let url = try #require(WebImageSearch.googleImagesURL(label: "1+1 = 苹果", spokenText: ""))
        #expect(url.absoluteString.contains("q=1%2B1%20%3D%20%E8%8B%B9%E6%9E%9C&"))
    }
}
