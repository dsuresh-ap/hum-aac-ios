// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import SwiftData
import HumConfig

/// Parent (edit) mode: the same grid the child sees, with edit affordances.
///
/// Tap an empty spot to add a tile (or a folder), tap a tile to edit it, drag a tile to move it.
/// Tiles only move when a parent drags them or chooses "Move to folder".
struct ParentEditorView: View {
    @Environment(AppModel.self) private var model
    @Query(sort: \Board.createdAt) private var boards: [Board]

    @State private var editor: TileEditorRequest?
    @State private var scenePhoto: ScenePhotoSheet.Request?
    @State private var showBoards = false
    @State private var showSettings = false
    @State private var showSharing = false
    @State private var showGuidedAccessTip = false
    @State private var showGridSize = false
    @State private var showHistory = false
    @State private var showAI = false
    @State private var showPaste = false
    @State private var showFinder = false
    @State private var errorMessage: String?
    @State private var notice: EditNotice?

    private var board: Board? {
        boards.first { $0.id == model.editingBoardID } ?? boards.first(where: \.isHome) ?? boards.first
    }

    private var anySheet: Bool {
        editor != nil || scenePhoto != nil || showBoards || showSettings || showSharing || showGridSize || showHistory || showAI || showPaste || showFinder
    }

    var body: some View {
        NavigationStack {
            Group {
                if let board {
                    VStack(spacing: 0) {
                        EditBand(
                            board: board,
                            parentName: model.editPath.last.flatMap { id in boards.first { $0.id == id }?.name },
                            onBack: model.backInEditor,
                            onGridSize: { showGridSize = true },
                            onChangePhoto: { changePhoto(of: board) })
                        // Below the band, not over it.
                        if let report = model.lastImport {
                            ImportBanner(report: report,
                                         onOpen: { model.editBoard($0); model.lastImport = nil },
                                         onClose: { model.lastImport = nil })
                        }
                        if board.isScene {
                            SceneEditor(board: board, editor: $editor, errorMessage: $errorMessage,
                                        openFolder: model.openFolderInEditor, changePhoto: { changePhoto(of: board) })
                                .id(board.id)  // another scene starts with nothing selected
                        } else {
                            EditGrid(board: board, editor: $editor, errorMessage: $errorMessage, notice: $notice,
                                     openFolder: model.openFolderInEditor)
                                .padding(Theme.gridPadding)
                            if !board.unplacedTiles.isEmpty {
                                UnplacedTray(board: board, editor: $editor)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let notice { NoticeBanner(notice: notice, onOpen: { model.openFolderInEditor($0); self.notice = nil }) }
                    }
                } else {
                    ContentUnavailableView {
                        Label("No boards yet", systemImage: "square.grid.3x3")
                    } actions: {
                        Button("Make a board") { showBoards = true }
                    }
                }
            }
            .background(Theme.background)
            .navigationTitle(board?.name ?? String(localized: "Boards"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar }
            // Page-sized on a big iPad, so the tile editor and the long forms aren't a small card in the
            // middle of the screen (BUGS.md, HUM-045). Same as before on iPhone and Mac.
            .sheet(item: $editor) { request in
                TileEditorSheet(request: request).modifier(PageSizedSheet())
            }
            .sheet(item: $scenePhoto) { ScenePhotoSheet(request: $0).modifier(PageSizedSheet()) }
            .sheet(isPresented: $showBoards) { BoardManagerView().modifier(PageSizedSheet()) }
            .sheet(isPresented: $showSettings) { SettingsView().modifier(PageSizedSheet()) }
            .sheet(isPresented: $showSharing) { SetupSharingView().modifier(PageSizedSheet()) }
            .sheet(isPresented: $showGridSize) { if let board { GridSizeSheet(board: board) } }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .sheet(isPresented: $showAI) { AIHelperView() }
            .sheet(isPresented: $showPaste) { PastePhrasesSheet() }
            .sheet(isPresented: $showFinder) { WordFinderView(purpose: .editor) { model.showInEditor($0) } }
            .alert("Can't do that", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("Tip: lock the app with Guided Access", isPresented: $showGuidedAccessTip) {
                Button("Got it", role: .cancel) { model.settings.hasSeenGuidedAccessTip = true }
            } message: {
                Text("To keep your child inside Hum, turn on Guided Access in Settings → Accessibility → Guided Access. Then triple-click the side (or Home) button while Hum is open.")
            }
            .task {
                #if os(iOS)
                // After the switch from the child's grid has settled: an alert asked for during the
                // transition can be dropped, and then the one-time tip never shows (BUGS.md, HUM-041).
                try? await Task.sleep(for: .milliseconds(700))
                if !model.settings.hasSeenGuidedAccessTip { showGuidedAccessTip = true }
                #endif
            }
            .task(id: notice?.id) {
                guard notice != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                notice = nil
            }
            // Menu-bar / hardware-keyboard commands. Off while a sheet is up, so ⌘N never opens a
            // second editor behind the first.
            .focusedSceneValue(\.editorCommands, anySheet ? nil : commands)
        }
        // The child's board has its own pictures: don't hold on to the editor's.
        .onDisappear { PlatformImage.thumbnails.removeAllObjects() }
    }

    private var commands: EditorCommands {
        EditorCommands(
            newTile: { addNew(folder: false) },
            newFolder: { addNew(folder: true) },
            newScene: newScene,
            pastePhrases: { showPaste = true },
            aiHelper: AIHelper.isSupportedOnThisDevice ? { showAI = true } : nil,
            gridSize: board?.isScene == true ? nil : { showGridSize = true },
            foldersList: { showBoards = true },
            find: { showFinder = true },
            back: model.editPath.isEmpty ? nil : { model.backInEditor() },
            home: { model.editBoard(boards.first(where: \.isHome)?.id) },
            history: { showHistory = true },
            sharing: { showSharing = true },
            settings: { showSettings = true },
            done: { model.mode = .child })
    }

    /// New tile or folder in the first empty spot of this board.
    private func addNew(folder: Bool) {
        guard let board else { return }
        if board.isScene {
            guard let spot = model.store.nextSpot(on: board) else {
                errorMessage = String(localized: "This photo already has as many parts as Hum can keep.")
                return
            }
            // It starts in the middle of the photo; the parent then moves it.
            editor = TileEditorRequest(kind: .new(boardID: board.id, row: spot.row, column: spot.column),
                                       startsAsFolder: folder, area: SceneEditing.middle(.box))
            return
        }
        guard let spot = model.store.firstEmptySpot(on: board) else {
            errorMessage = String(localized: "\(board.name) is full. Make the tiles smaller (the size button at the top right) or hide a tile you don't need.")
            return
        }
        editor = TileEditorRequest(kind: .new(boardID: board.id, row: spot.row, column: spot.column), startsAsFolder: folder)
    }

    /// A new photo scene, with its folder tile on this board.
    private func newScene() {
        guard let board else { return }
        scenePhoto = ScenePhotoSheet.Request(hostID: board.id)
    }

    private func changePhoto(of scene: Board) {
        scenePhoto = ScenePhotoSheet.Request(sceneID: scene.id, hostID: scene.id)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            // The word, not a bare checkmark: it's how a parent gets back to their child's board.
            Button("Done") { model.mode = .child }
                .accessibilityIdentifier("exitParentMode")
        }
        #if os(iOS)
        // Next to Done, so it never hides in the toolbar's "⋯" menu on iPhone.
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("settings")
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("New tile", systemImage: "plus.square") { addNew(folder: false) }
                Button("New folder", systemImage: "folder.badge.plus") { addNew(folder: true) }
                Button("New photo scene…", systemImage: "photo.badge.plus", action: newScene)
                Button("Paste phrases…", systemImage: "list.bullet.rectangle") { showPaste = true }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Add a tile, a folder, or many phrases at once")
            .accessibilityIdentifier("addMenu")

            Menu {
                Picker("Board", selection: Binding(get: { board?.id }, set: { model.editBoard($0) })) {
                    // Home first, then A→Z: a big import can add a hundred folders.
                    ForEach(boards.homeFirst()) { b in
                        Label(b.name, systemImage: b.isHome ? "house" : "folder").tag(Optional(b.id))
                    }
                }
                Divider()
                Button("Home & folders…", systemImage: "rectangle.stack") { showBoards = true }
            } label: {
                Label("Home & folders", systemImage: "rectangle.stack")
            }
            .help("Go to another board, or manage Home and folders")
            .accessibilityIdentifier("boardsMenu")

            Button {
                showFinder = true
            } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            .help("Find a tile or folder")
            .accessibilityIdentifier("findTile")

            Button {
                model.store.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!(model.store.undoManager?.canUndo ?? false))
            .keyboardShortcut("z", modifiers: .command)
            .help("Undo the last change")

            // Only on devices with Apple Intelligence (hidden elsewhere, as the spec asks).
            if AIHelper.isSupportedOnThisDevice {
                Button {
                    showAI = true
                } label: {
                    Label("Help me set up", systemImage: "sparkles")
                }
                .help("Suggest tiles from what your child says")
                .accessibilityIdentifier("aiHelper")
            }

            Button {
                showHistory = true
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .help("What your child said recently")
            .accessibilityIdentifier("history")

            Button {
                showSharing = true
            } label: {
                Label("Share & sync", systemImage: "square.and.arrow.up.on.square")
            }
            .help("Copy your boards to another device, or keep your devices in sync")
            .accessibilityIdentifier("setupSharing")

            #if os(macOS)
            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Voice, tiles and the grown-up lock")
            .accessibilityIdentifier("settings")
            #endif
        }
    }
}

/// What the tile editor sheet is editing.
struct TileEditorRequest: Identifiable {
    enum Kind { case new(boardID: UUID, row: Int, column: Int), edit(tileID: UUID) }
    let id = UUID()
    let kind: Kind
    /// "New folder": the sheet asks for a name first and makes the folder on Save.
    var startsAsFolder = false
    /// Where a new tile is in the scene's photo.
    var area: HumArea?
}
