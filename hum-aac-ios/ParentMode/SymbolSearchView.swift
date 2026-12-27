// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// Searches the online symbol libraries together and shows the results as one grid. Searching is the only thing
/// that uses the network, and only the search word is sent.
struct SymbolSearchView: View {
    let initialQuery: String
    /// The picture and the credit of the set it came from.
    let onPick: (Data, String) -> Void

    @State private var query = ""
    @State private var results: [SymbolLibrary.Symbol] = []
    @State private var searched = false
    @State private var working = false
    @State private var downloading: String?
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search symbols, e.g. swing", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { Task { await runSearch() } }
                Button("Search") { Task { await runSearch() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
            }
            ScrollView {
                if working && results.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if searched && results.isEmpty && errorMessage == nil {
                    Text("No symbols for “\(query)”. Try a simpler word, like “drink” instead of “let's have juice”.")
                        .foregroundStyle(.secondary).padding(.vertical)
                }
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(results) { symbol in
                        Button {
                            Task { await pick(symbol) }
                        } label: {
                            VStack(spacing: 4) {
                                SymbolThumbnail(symbol: symbol)
                                    .frame(width: 88, height: 88)
                                    .overlay { if downloading == symbol.id { ProgressView() } }
                                Text(symbol.keyword).font(.caption).foregroundStyle(.black).lineLimit(1)
                            }
                            .padding(6)
                            .background(Color.white, in: .rect(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .disabled(downloading != nil)
                        .accessibilityLabel("Symbol: \(symbol.keyword)")
                        .accessibilityValue(symbol.source.name)
                    }
                }
                // After the results, so two credits don't crowd them out above the keyboard.
                Text(SymbolLibrary.credits)
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            Text("Searching sends only your search word to \(Self.setNames). The symbol you pick is saved in the tile, so it works offline.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .task {
            guard query.isEmpty else { return }
            query = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            focused = true
            if !query.isEmpty { await runSearch() }
        }
    }

    private static var setNames: String { SymbolLibrary.Source.allCases.map(\.name).formatted(.list(type: .and)) }

    private func runSearch() async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        working = true
        errorMessage = nil
        defer { working = false; searched = true }
        do {
            let found = try await SymbolLibrary.searchAll(query)
            results = found.symbols
            if let missing = found.missing.first {
                errorMessage = String(localized: "\(missing.name) didn't answer, so its symbols are missing. Try again in a moment.",
                                      comment: "The argument is a symbol library's name, like ARASAAC. Symbols from the other library are shown.")
            }
        } catch {
            results = []
            errorMessage = error.localizedDescription
        }
    }

    private func pick(_ symbol: SymbolLibrary.Symbol) async {
        downloading = symbol.id
        defer { downloading = nil }
        do {
            let raw = try await SymbolLibrary.download(symbol)
            guard let picture = await ImageProcessing.tileImageDataAllowingSVG(from: raw) else { throw SymbolLibrary.SearchError.failed }
            onPick(picture, symbol.source.credit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A symbol's preview. Loaded through the same image path as tiles, because Mulberry symbols are SVG.
private struct SymbolThumbnail: View {
    let symbol: SymbolLibrary.Symbol
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            } else {
                ProgressView()
            }
        }
        .task(id: symbol.id) {
            guard let data = try? await SymbolLibrary.download(symbol),
                  let jpeg = await ImageProcessing.tileImageDataAllowingSVG(from: data) else { failed = true; return }
            image = PlatformImage.thumbnail(jpeg, maxPixels: 200)
        }
    }
}
