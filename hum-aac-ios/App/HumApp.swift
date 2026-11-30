// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig
import SwiftData
import UniformTypeIdentifiers
import AppIntents
import os

@main
struct HumApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var appDelegate: MacAppDelegate
    #endif

    init() {
        // Emoji search words and the praise check in Hum's language (HumConfig's own lists are English).
        ContentLanguage.install()
        // UI tests start from a clean, in-memory store and fresh settings.
        let testing = ProcessInfo.processInfo.arguments.contains("-uiTesting")
        let defaults = testing ? UserDefaults(suiteName: "HumUITests-\(UUID().uuidString)")! : .standard
        let model = AppModel(
            container: Persistence.makeContainer(inMemory: testing, iCloud: !testing && DeviceSettings(defaults: defaults).iCloudSyncEnabled),
            settings: DeviceSettings(defaults: defaults),
            history: SpeechHistory(fileURL: testing ? nil : SpeechHistory.defaultURL))
        if testing && ProcessInfo.processInfo.arguments.contains("-fakeObjectNames") {
            model.objectClassifier = UITestObjectClassifier()
        }
        if testing && ProcessInfo.processInfo.arguments.contains("-fakeCamera") {
            model.usesFakeCamera = true
        }
        _model = State(initialValue: model)
        // Shortcuts and Siri actions use this same model (Intents/ChildIntents.swift).
        AppDependencyManager.shared.add(dependency: model)
        // So does the car's screen (CarPlay/CarPlaySceneDelegate.swift).
        CarPlayHost.model = model
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .modelContainer(model.container)
                .task {
                    model.launch()
                    // Screenshot/UI-test helpers. Only active with -uiTesting (in-memory store).
                    let args = ProcessInfo.processInfo.arguments
                    if args.contains("-uiTesting") {
                        if args.contains("-skipFirstRun") {
                            model.settings.hasSeenGuidedAccessTip = true
                            // UI tests were written around Hum 1.0's starter; -newStarter loads today's.
                            model.finishFirstRun(args.contains("-newStarter") ? .starter : .legacyStarter)
                        }
                        if args.contains("-demoPendingImport") { UITestFixtures.queueImport(model) }
                        if args.contains("-startInParent") { model.mode = .parent }
                        if args.contains("-darkMode") { model.settings.appearance = .dark }
                        if args.contains("-lightMode") { model.settings.appearance = .light }
                        if args.contains("-whatsThisCamera") { model.settings.whatsThisCamera = true }
                        if args.contains("-showHistory") { model.settings.showHistory = true }
                        if args.contains("-demoFolder") { UITestFixtures.addFoodFolder(model) }
                        if args.contains("-wideHome") { UITestFixtures.widenHome(model) }
                        if args.contains("-tallHome") { UITestFixtures.lengthenHome(model) }
                        if args.contains("-demoHistory") { UITestFixtures.addHistory(model) }
                        // A .hum file to import, as if it arrived through "Open in Hum".
                        if let i = args.firstIndex(of: "-importFile"), i + 1 < args.count {
                            let url = URL(fileURLWithPath: args[i + 1])
                            if args.contains("-uiTestingSlowImport") {
                                // Keeps "Checking…" on screen long enough to see and cancel.
                                model.checkImport(ImportCheck(fileName: url.lastPathComponent)) { service in
                                    try await Task.sleep(for: .seconds(30))
                                    return try await service.prepare(url: url)
                                }
                            } else {
                                model.requestImport(url: url)
                            }
                        }
                        if args.contains("-openFolder"), let snack = model.snapshot?.cells.joined().compactMap({ $0 }).first(where: { $0.linkedBoardID != nil }) {
                            model.tap(snack, tapTime: mach_absolute_time())
                        }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 400)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 820)
        #endif
        .commands { EditorMenuCommands() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.speech.start()
            case .background: model.speech.pause()
            default: break
            }
        }
    }
}

#if os(macOS)
/// Hum has one window (File → New Window is replaced by the editor's commands), so closing it quits,
/// as Apple suggests for a single-window app. Otherwise Hum would keep running with no window and no
/// menu item to bring one back. Boards are saved as they change (BoardStore), so nothing is lost.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

#endif
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showFirstRunImporter = false

    var body: some View {
        @Bindable var model = model
        Group {
            if model.needsFirstRun {
                FirstRunView { showFirstRunImporter = true }
            } else {
                switch model.mode {
                case .child: ChildBoardView()
                case .parent: ParentEditorView()
                }
            }
        }
        .preferredColorScheme(colorScheme)
        // "Open in Hum", AirDrop and Finder double-click.
        .onOpenURL { url in if url.isFileURL { model.requestImport(url: url) } }
        // The preview only appears in parent mode (or during setup, where a parent is choosing "Import a
        // setup"). A file that arrives while the child is using Hum waits until a parent opens grown-up
        // settings. Setup & sharing shows its own.
        .modifier(ImportPreviewHost(isActive: (model.mode == .parent || model.needsFirstRun) && !model.importHostedBySheet))
        .fileImporter(isPresented: $showFirstRunImporter, allowedContentTypes: [.humPackage, .json, .zip]) { result in
            if case .success(let url) = result { model.requestImport(url: url) }
        }
        #if os(macOS)
        .modifier(HumFileDrop(isEnabled: model.mode == .parent || model.needsFirstRun))
        #endif
    }

    private var colorScheme: ColorScheme? {
        switch model.settings.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

#if os(macOS)
/// Imports a .hum (or hum.json) file dragged in from Finder. A sheet is its own window on the Mac, so
/// Setup & sharing adds this too: drops on a sheet never reach the window behind it.
struct HumFileDrop: ViewModifier {
    @Environment(AppModel.self) private var model
    var isEnabled = true

    func body(content: Content) -> some View {
        content.dropDestination(for: URL.self) { urls, _ in
            guard isEnabled, let url = urls.first(where: \.isFileURL) else { return false }
            model.requestImport(url: url)
            return true
        }
    }
}
#endif

/// Stands in for Vision in UI tests (-uiTesting -fakeObjectNames): the first photo is a dog, the next has
/// long names, the third has nothing Hum can name, then they take turns.
nonisolated final class UITestObjectClassifier: ObjectClassifying {
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    func classify(_ imageData: Data) async -> [ObjectGuess] {
        let call = calls.withLock { count in
            defer { count += 1 }
            return count
        }
        let names = [["animal", "dog", "food_bowl", "leash"], ["balloon_hotair", "jack_o_lantern", "play_card"], []][call % 3]
        return names.map { ObjectGuess(identifier: $0, confidence: 0.9) }
    }
}

/// Small, deterministic setups for UI tests and screenshots. Only reachable with -uiTesting.
@MainActor
enum UITestFixtures {
    /// Makes Home 6 columns wide (tiles keep their spots), too wide for a phone: it gets a phone layout.
    static func widenHome(_ model: AppModel) {
        guard let home = model.store.boards().first(where: \.isHome) else { return }
        try? model.store.resize(home, rows: home.rows, columns: 6)
        model.goHome()
    }

    /// Makes Home 12 rows tall (tiles keep their spots) with a tile in the last row: the board scrolls.
    static func lengthenHome(_ model: AppModel) {
        guard let home = model.store.boards().first(where: \.isHome) else { return }
        try? model.store.resize(home, rows: 12, columns: home.columns)
        if let tile = try? model.store.addTile(to: home, row: 11, column: 0, label: "bottom", spokenText: "All the way down!") {
            tile.symbol = "⬇️"
        }
        model.goHome()
    }

    /// Turns the starter "snack" tile into a folder that opens a Food board.
    static func addFoodFolder(_ model: AppModel) {
        guard let home = model.store.boards().first(where: \.isHome),
              let snack = home.placedTiles.first(where: { $0.label == "snack" }) else { return }
        let food = model.store.makeFolder(named: "Food", for: snack, rows: 2, columns: 3)
        let items: [(String, String, String)] = [("crackers", "Let's have crackers!", "🍘"), ("apple", "Let's have apple!", "🍎"),
                                                 ("juice", "Let's have juice!", "🧃"), ("all done", "All done", "✅")]
        for (i, item) in items.enumerated() {
            if let tile = try? model.store.addTile(to: food, row: i / 3, column: i % 3, label: item.0, spokenText: item.1) {
                tile.symbol = item.2
                tile.function = item.0 == "all done" ? .protest : .request
            }
        }
        model.goHome()
    }

    /// An import of one new tile ("All aboard!") into Home's free spot, waiting for the preview.
    static func queueImport(_ model: AppModel) {
        var doc = ConfigBridge.export(boards: model.store.boards()).document
        guard let home = doc.boards.firstIndex(where: \.isHome) else { return }
        doc.boards[home].tiles = [HumTile(label: "all aboard", spokenText: "All aboard!", row: 3, column: 3, function: .request)]
        model.pendingImport = ImportService(model: model).prepare(loaded: LoadedConfig(document: doc), fileName: "Trains.hum")
    }

    static func addHistory(_ model: AppModel) {
        let start = Date.now.addingTimeInterval(-300)
        for (i, phrase) in ["Hi!", "Let's go!", "Uh oh!", "Uh oh!", "Look at that!", "Let's have crackers!"].enumerated() {
            model.history.add(label: phrase, spokenText: phrase, function: i % 2 == 0 ? .connection : .request, colorHex: nil,
                              at: start.addingTimeInterval(Double(i) * 30))
        }
        model.settings.showHistory = true
    }
}
