// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftData
import HumConfig

/// First-run setup: the board Hum starts with.
extension AppModel {
    /// Finishes first-run setup with the parent's choice.
    /// `legacyStarter` is Hum 1.0's starter: only tests and UI tests use it, as sample data.
    enum StartChoice { case starter, legacyStarter, empty(rows: Int, columns: Int) }

    func finishFirstRun(_ choice: StartChoice) {
        switch choice {
        case .starter:
            try? loadStarterBoard()
        case .legacyStarter:
            try? loadStarterBoard(from: StarterBoard.legacyURL)
        case .empty(let rows, let columns):
            if ((try? context.fetchCount(FetchDescriptor<Board>())) ?? 0) == 0 {
                store.createBoard(name: String(localized: "Home"), rows: rows, columns: columns)
            }
        }
        settings.hasCompletedSetup = true
        needsFirstRun = false
        store.clearUndo()
        goHome()
    }

    /// Setup started with "Import a setup" and the import finished: setup is done. The file's own Home
    /// is Home, because nothing was made before it.
    func finishFirstRunAfterImport() {
        settings.hasCompletedSetup = true
        needsFirstRun = false
        store.clearUndo()
        lastImport = nil
        goHome()
    }

    /// The starter ships as `starter.hum` (and `starter.<language>.hum` for languages that have their own)
    /// and loads through the normal import path, pictures included.
    func loadStarterBoard(from url: URL? = StarterBoard.url) throws {
        guard let url else { return }
        let loaded = try HumConfigLoader.load(try Data(contentsOf: url))
        let existing = ConfigBridge.export(boards: store.boards()).document
        let plan = MergePlanner.plan(existing: existing, incoming: loaded.document, mode: .merge)
        try ConfigBridge.apply(plan, media: loaded.media, in: context)
        if let s = loaded.document.settings { settings.apply(s) }
        applySpeechSettings()
    }
}
