// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@testable import Hum

/// Symbol search parsing and turning symbol pictures into tile images (offline: no network in tests).
@Suite("Symbols")
struct SymbolTests {
    @Test func arasaacResultsParseAndSkipViolentOnes() throws {
        let json = """
            [{"_id": 11461, "keywords": [{"keyword": "juice", "type": 2}], "violence": false},
             {"_id": 99, "keywords": [{"keyword": "fight"}], "violence": true},
             {"_id": 7, "keywords": []}]
            """
        let symbols = try SymbolLibrary.parse(Data(json.utf8))
        #expect(symbols.map(\.id) == ["arasaac-11461", "arasaac-7"])
        #expect(symbols.first?.keyword == "juice")
        #expect(symbols.allSatisfy { $0.source == .arasaac })
        #expect(symbols.first?.imageURL.absoluteString == "https://static.arasaac.org/pictograms/11461/11461_500.png")
        #expect(throws: SymbolLibrary.SearchError.self) { try SymbolLibrary.parse(Data("not json".utf8)) }
    }

    @Test func mulberryResultsParse() throws {
        let json = """
            [{"id": 44, "text": "Apple", "picto": {"id": 3160, "symbolset_id": 13,
              "image_url": "https://globalsymbols.com/uploads/x/13_3160.svg", "native_format": "svg"}},
             {"id": 45, "text": "Bad", "picto": {"id": 1, "symbolset_id": 13, "image_url": "http://insecure/x.svg"}}]
            """
        let symbols = try SymbolLibrary.parseGlobalSymbols(Data(json.utf8))
        #expect(symbols.map(\.keyword) == ["Apple"])  // only https images
        #expect(symbols.first?.imageURL.pathExtension == "svg")
        #expect(symbols.first?.source == .mulberry)
    }

    @Test func bothSetsShareOneListAndKeepTheirCredit() throws {
        let found = try SymbolLibrary.combine([(.arasaac, .success([symbol("a1", .arasaac), symbol("a2", .arasaac), symbol("a3", .arasaac)])),
                                               (.mulberry, .success([symbol("m1", .mulberry)]))])
        #expect(found.symbols.map(\.id) == ["a1", "m1", "a2", "a3"])
        #expect(found.symbols[1].source.credit.contains("Mulberry"))
        #expect(found.missing.isEmpty)
    }

    @Test func oneSetFailingStillShowsTheOther() throws {
        let down: SymbolLibrary.Answer = (.arasaac, .failure(SymbolLibrary.SearchError.failed))
        let found = try SymbolLibrary.combine([down, (.mulberry, .success([symbol("m1", .mulberry)]))])
        #expect(found.symbols.map(\.id) == ["m1"])
        #expect(found.missing == [.arasaac])
        // Nothing to show and a set didn't answer: an error, not "no symbols".
        #expect(throws: SymbolLibrary.SearchError.self) { try SymbolLibrary.combine([down, (.mulberry, .success([]))]) }
        #expect(try SymbolLibrary.combine([(.arasaac, .success([])), (.mulberry, .success([]))]).symbols.isEmpty)
    }

    private func symbol(_ id: String, _ source: SymbolLibrary.Source) -> SymbolLibrary.Symbol {
        let url = URL(string: "https://example.invalid/\(id).png")!
        return .init(id: id, source: source, keyword: id, thumbnailURL: url, imageURL: url)
    }

    /// A symbol PNG with a see-through background must not turn black as a JPEG.
    @Test func transparentPicturesGetAWhiteBackground() throws {
        let png = try #require(Self.transparentPNG())
        let jpeg = try #require(ImageProcessing.tileImageData(from: png))
        #expect(try Self.cornerBrightness(jpeg) > 0.95)
    }

    /// Mulberry symbols are SVG: NSImage draws them on macOS, WebKit on iOS.
    @MainActor
    @Test(.needsWebKit) func svgSymbolsBecomeTileImages() async throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="100" height="50" viewBox="0 0 100 50">
            <circle cx="50" cy="25" r="20" fill="red"/></svg>
            """
        let jpeg = try #require(await ImageProcessing.tileImageDataAllowingSVG(from: Data(svg.utf8)), "SVG should render on this platform")
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(image.width, image.height) <= ImageProcessing.maxPixelSize)
        #expect(max(image.width, image.height) >= 256)
        #expect(try Self.cornerBrightness(jpeg) > 0.95)
        #expect(try Self.centerIsRed(jpeg))
        #expect(await ImageProcessing.tileImageDataAllowingSVG(from: Data("hello".utf8)) == nil)
    }

    #if canImport(UIKit)
    /// An imported SVG must never make WebKit open a web address: a meta refresh would tell a stranger
    /// the family's IP address and when they opened the file.
    @MainActor
    @Test(.needsWebKit) func svgPicturesCannotOpenWebAddresses() async throws {
        // Next to the picture: not an SVG file, so nothing is drawn.
        let beside = #"<meta http-equiv="refresh" content="0;url=https://attacker.invalid/a">"#
            + #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><circle cx="20" cy="20" r="15" fill="red"/></svg>"#
        #expect(await ImageProcessing.tileImageDataAllowingSVG(from: Data(beside.utf8)) == nil)
        // Inside the picture: drawn as an image, which runs nothing and loads nothing.
        let inside = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><foreignObject width="40" height="40">
            <meta xmlns="http://www.w3.org/1999/xhtml" http-equiv="refresh" content="0;url=https://attacker.invalid/b"/>
            </foreignObject><image href="https://attacker.invalid/c.png" width="40" height="40"/>
            <circle cx="20" cy="20" r="15" fill="red"/></svg>
            """
        let jpeg = try #require(await ImageProcessing.tileImageDataAllowingSVG(from: Data(inside.utf8)))
        #expect(try Self.centerIsRed(jpeg))
        try await Task.sleep(for: .seconds(2))  // a refresh fires after the page loads
        #expect(!SVGRenderer.blockedNavigations.contains { $0.host == "attacker.invalid" }, "nothing tried to navigate")
    }

    /// The renderer's web views cancel any navigation away from their own page.
    @MainActor
    @Test(.needsWebKit) func svgWebViewsCancelNavigation() async throws {
        let target = try #require(URL(string: "https://refresh.invalid/"))
        let html = #"<!doctype html><html><head><meta http-equiv="refresh" content="0;url=\#(target)"></head></html>"#
        _ = await SVGRenderer.snapshot(html, points: 64)
        for _ in 0..<50 where !SVGRenderer.blockedNavigations.contains(target) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(SVGRenderer.blockedNavigations.contains(target))
    }
    #endif

    @Test func onlyWellFormedSVGFilesAreDrawn() {
        #expect(SVGRenderer.isSVGDocument(Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8)))
        #expect(!SVGRenderer.isSVGDocument(Data(#"<meta http-equiv="refresh" content="0"><svg/>"#.utf8)))
        #expect(!SVGRenderer.isSVGDocument(Data("<html><svg/></html>".utf8)))
        #expect(!SVGRenderer.isSVGDocument(Data("<svg>".utf8)))
        #expect(SVGRenderer.withNamespace("<svg width=\"4\"/>") == #"<svg xmlns="http://www.w3.org/2000/svg" width="4"/>"#)
        let ready = #"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="x"/>"#
        #expect(SVGRenderer.withNamespace(ready) == ready)
    }

    @Test func svgWithoutViewBoxGetsOne() {
        #expect(SVGRenderer.withViewBox(#"<svg xmlns="x" width="40" height="30.5"><g/></svg>"#)
                == #"<svg viewBox="0 0 40 30.5" xmlns="x" width="40" height="30.5"><g/></svg>"#)
        let ready = #"<svg viewBox="0 0 10 10" width="5" height="5"/>"#
        #expect(SVGRenderer.withViewBox(ready) == ready)
        #expect(SVGRenderer.withViewBox("<svg><g/></svg>") == "<svg><g/></svg>")
    }

    // MARK: Helpers

    static func transparentPNG() -> Data? {
        guard let context = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 5, y: 5, width: 10, height: 10))  // corners stay transparent
        guard let image = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func centerIsRed(_ data: Data) throws -> Bool {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let center = try #require(image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] > 200 && pixel[1] < 80 && pixel[2] < 80
    }

    /// Brightness (0...1) of the top-left pixel.
    static func cornerBrightness(_ data: Data) throws -> Double {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 1 - image.height, width: image.width, height: image.height))
        return Double(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / (3 * 255)
    }
}

extension Trait where Self == ConditionTrait {
    /// For tests that draw SVGs with WebKit. In GitHub's iOS simulator WebKit's processes take up to 40 s
    /// to start and then stop responding, so CI (which sets TEST_RUNNER_HUM_CI=1) skips these.
    static var needsWebKit: Self {
        .enabled(if: ProcessInfo.processInfo.environment["HUM_CI"] != "1",
                 "WebKit doesn't start reliably in the CI simulator")
    }
}

@Suite("Symbol search languages")
struct SymbolLanguageTests {
    @Test func eachServiceGetsItsOwnLanguageCode() {
        #expect(SymbolLibrary.language(for: .arasaac, code: "es") == "es")
        #expect(SymbolLibrary.language(for: .arasaac, code: "cy") == "en", "ARASAAC has no Welsh: English")
        #expect(SymbolLibrary.language(for: .mulberry, code: "es") == "spa")
        #expect(SymbolLibrary.language(for: .mulberry, code: "en") == "eng")
        let url = SymbolLibrary.searchURL("zumo", source: .mulberry, language: "spa")
        #expect(url?.query?.contains("language=spa") == true)
    }
}
