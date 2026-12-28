// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Settings → Pronunciation: the way to the list, and how many words are on it.
struct PronunciationSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            NavigationLink {
                PronunciationListView()
            } label: {
                LabeledContent("Pronunciation") {
                    Text(model.settings.pronunciations.count, format: .number)
                }
            }
            .accessibilityIdentifier("settings.pronunciation")
        } footer: {
            Text("If the voice says a name or a word wrong, write how it should sound. That corrects it on every tile.")
        }
    }
}

/// The words the voice says differently from how they're written (Pronunciation.swift).
private struct PronunciationListView: View {
    @Environment(AppModel.self) private var model
    /// The entry being added or changed.
    @State private var editing: PronunciationEntry?

    private var entries: [PronunciationEntry] {
        model.settings.pronunciations.sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section {
                ForEach(entries) { entry in
                    row(for: entry)
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { delete([entry.id]) }
                        }
                }
                .onDelete { offsets in delete(offsets.map { entries[$0].id }) }
                Button("Add a word", systemImage: "plus.circle") { editing = PronunciationEntry() }
                    .accessibilityIdentifier("pronunciation.add")
            } footer: {
                Text("Tiles still show the word as you wrote it. Only the voice changes. Your recordings stay the same. This list stays on this device. It isn't synced or included when you export boards.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Pronunciation")
        .sheet(item: $editing) { entry in
            PronunciationEditor(entry: entry, isNew: !entries.contains { $0.id == entry.id },
                                save: save, delete: { delete([entry.id]) })
        }
    }

    private func row(for entry: PronunciationEntry) -> some View {
        HStack {
            Button { editing = entry } label: {
                VStack(alignment: .leading) {
                    Text(entry.word)
                    Text(entry.sayAs).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Changes how this word is said")
            PlayWordButton(text: entry.sayAs, label: Text("Play \(entry.word)"))
        }
    }

    /// One entry per word: saving a word that's already on the list replaces the older entry.
    private func save(_ entry: PronunciationEntry) {
        model.settings.pronunciations.removeAll { $0.id == entry.id || Pronunciation.isSameWord($0.word, entry.word) }
        model.settings.pronunciations.append(entry)
        model.applyVoiceChange()
    }

    private func delete(_ ids: [UUID]) {
        model.settings.pronunciations.removeAll { ids.contains($0.id) }
        model.applyVoiceChange()
    }
}

/// Adds or changes one word, with a Play button for how it sounds now and for the new spelling.
private struct PronunciationEditor: View {
    @State var entry: PronunciationEntry
    let isNew: Bool
    let save: (PronunciationEntry) -> Void
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    private enum Field { case word, sayAs }

    private var word: String { entry.word.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sayAs: String { entry.sayAs.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Word", text: $entry.word, prompt: Text("e.g. Siobhan"))
                            .focused($focus, equals: .word)
                            .onSubmit { focus = .sayAs }
                            .accessibilityIdentifier("pronunciation.word")
                        PlayWordButton(text: word, label: Text("Hear the word as it's written"))
                    }
                } header: {
                    Text("Word on your tiles")
                }
                Section {
                    HStack {
                        TextField("Say it like", text: $entry.sayAs, prompt: Text("e.g. shih-vawn"))
                            .focused($focus, equals: .sayAs)
                            .onSubmit(submit)
                            .accessibilityIdentifier("pronunciation.sayAs")
                        PlayWordButton(text: sayAs, label: Text("Hear the new way"))
                    }
                    // A spelling of a sound isn't a word: don't let the keyboard "fix" it.
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                } header: {
                    Text("Say it like")
                } footer: {
                    Text("Write it the way it sounds. Press Play, and change the letters until it sounds right.")
                }
                if !isNew {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        delete()
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
            .labelsHidden()
            #endif
            .navigationTitle(isNew ? "Add a word" : "Change a word")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: submit)
                        .disabled(word.isEmpty || sayAs.isEmpty)
                        .accessibilityIdentifier("pronunciation.save")
                }
            }
            .onAppear { if isNew { focus = .word } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    private func submit() {
        guard !word.isEmpty, !sayAs.isEmpty else { return }
        save(PronunciationEntry(id: entry.id, word: word, sayAs: sayAs))
        dismiss()
    }
}

/// Says one word exactly as it's written here.
private struct PlayWordButton: View {
    let text: String
    let label: Text
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.speech.tryOut(text) } label: { Image(systemName: "play.circle") }
            .buttonStyle(.borderless)
            .disabled(text.isEmpty)
            .accessibilityLabel(label)
            .help(label)
    }
}
