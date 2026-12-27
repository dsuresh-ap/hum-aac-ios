// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import HumConfig
import SwiftData
import UniformTypeIdentifiers
import AppIntents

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
        let testing = UITestLaunch.isActive
        let defaults = testing ? UserDefaults(suiteName: "HumUITests-\(UUID().uuidString)")! : .standard
        let model = AppModel(
            container: Persistence.makeContainer(inMemory: testing, iCloud: !testing && DeviceSettings(defaults: defaults).iCloudSyncEnabled),
            settings: DeviceSettings(defaults: defaults),
            history: SpeechHistory(fileURL: testing ? nil : SpeechHistory.defaultURL))
        UITestLaunch.useFakes(in: model)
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
                    UITestLaunch.applyArguments(to: model)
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
