// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig

/// Searches the online symbol libraries and shows the results as a grid. Searching is the only thing
/// that uses the network, and only the search word is sent.
struct SymbolSearchView: View {
    let initialQuery: String
    /// The picture and the credit of the set it came from.
    let onPick: (Data, String) -> Void

    @AppStorage("symbolSource") private var source: SymbolLibrary.Source = .arasaac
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
            Picker("Symbol set", selection: $source) {
                ForEach(SymbolLibrary.Source.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: source) { Task { await runSearch() } }
            if let errorMessage {
                Label(errorMessage, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
            }
            ScrollView {
                if working && results.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if searched && results.isEmpty && errorMessage == nil {
                    Text("No symbols for “\(query)”. Try a simpler word, like “drink” instead of “let's have juice”, or the other symbol set.")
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
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Searching sends only your search word to \(source.name). The symbol you pick is saved in the tile, so it works offline.")
                Text(source.credit)
            }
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

    private func runSearch() async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        working = true
        errorMessage = nil
        defer { working = false; searched = true }
        do {
            results = try await SymbolLibrary.search(query, in: source)
            // A whole phrase rarely matches: fall back to its most picture-able word.
            if results.isEmpty, query.contains(" "), let word = EmojiSuggester.tokens(query).max(by: { $0.count < $1.count }) {
                results = try await SymbolLibrary.search(word, in: source)
            }
        } catch {
            results = []
            errorMessage = error.localizedDescription
        }
    }

    private func pick(_ symbol: SymbolLibrary.Symbol) async {
        downloading = symbol.id
        defer { downloading = nil }
        // The set the symbol came from, even if the parent switches sets while it downloads.
        let credit = source.credit
        do {
            let raw = try await SymbolLibrary.download(symbol)
            guard let picture = await ImageProcessing.tileImageDataAllowingSVG(from: raw) else { throw SymbolLibrary.SearchError.failed }
            onPick(picture, credit)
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
