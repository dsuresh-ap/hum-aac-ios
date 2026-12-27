// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig
#if os(macOS)
import AppKit
#endif

/// Choose a tile's picture: an emoji (offline: suggestions from the tile's words, AAC-focused
/// categories, search, any emoji from the keyboard) or an AAC symbol from the online library.
struct EmojiPickerView: View {
    enum Source: String, CaseIterable, Identifiable {
        case emoji, symbols

        var id: String { rawValue }

        var title: String {
            switch self {
            case .emoji: String(localized: "Emoji")
            case .symbols: String(localized: "Symbols", comment: "AAC picture symbols from an online library, like ARASAAC.")
            }
        }
    }

    @Binding var selection: String
    let label: String
    let spokenText: String
    /// A chosen symbol's picture (already a tile-ready JPEG) and its symbol set's credit. The picture
    /// becomes the tile's image, like a photo; the credit stays with it.
    var onSymbol: ((Data, String) -> Void)? = nil
    @State var source: Source = .emoji

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var suggested: [String] { EmojiSuggester.suggestions(label: label, spokenText: spokenText, limit: 12) }
    private let columns = [GridItem(.adaptive(minimum: 52), spacing: 8)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if onSymbol != nil {
                    Picker("Picture", selection: $source) {
                        ForEach(Source.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding([.horizontal, .top])
                }
                switch source {
                case .emoji: emojiList
                case .symbols:
                    SymbolSearchView(initialQuery: label.isEmpty ? spokenText : label) { data, credit in
                        onSymbol?(data, credit)
                        dismiss()
                    }
                }
            }
            .navigationTitle(source == .emoji ? "Choose an emoji" : "Find a symbol")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !selection.isEmpty && source == .emoji {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("No emoji") { choose("") }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private var emojiList: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if search.isEmpty {
                        if !suggested.isEmpty { group(String(localized: "Suggested for this tile"), suggested) }
                        ForEach(EmojiSuggester.categories) { category in
                            group(category.localizedName, category.entries.map(\.emoji))
                        }
                    } else {
                        let found = EmojiSuggester.search(search)
                        if found.isEmpty {
                            Text("No match. Try another word, or type any emoji below.")
                                .foregroundStyle(.secondary)
                        } else {
                            group(String(localized: "Matches"), found)
                        }
                    }
                    anyEmoji
                }
                .padding()
            }
            .searchable(text: $search, prompt: "Search, e.g. juice or train")
    }

    private func group(_ title: String, _ emoji: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(emoji, id: \.self) { item in
                    Button { choose(item) } label: {
                        Text(item)
                            .font(.system(size: 32))
                            .frame(width: 52, height: 52)
                            .background(item == selection ? Color.accentColor.opacity(0.25) : Theme.chrome,
                                        in: .rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Any emoji at all, from the system emoji keyboard or character viewer.
    private var anyEmoji: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Any other emoji").font(.headline)
            HStack {
                TextField("Type or paste an emoji", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
                    .frame(maxWidth: 220)
                    .onChange(of: typed) { _, new in
                        if let last = new.last, EmojiSuggester.isSingleEmoji(String(last)) { choose(String(last)) }
                    }
                #if os(macOS)
                Button("Show all emoji…", systemImage: "face.smiling") {
                    typing = true
                    NSApp.orderFrontCharacterPalette(nil)
                }
                #endif
            }
            #if os(iOS)
            Text("Tap the field, then the 🌐 or 😀 key on the keyboard.").font(.footnote).foregroundStyle(.secondary)
            #endif
        }
    }

    private func choose(_ emoji: String) {
        selection = emoji
        dismiss()
    }
}
