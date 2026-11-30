// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import AVFoundation
import Observation
import SwiftData
import CoreData
import HumConfig
import CoreGraphics
import ImageIO
#if os(iOS)
import UIKit
#endif

/// What the child grid draws: a frozen copy of one board.
///
/// Child mode renders from this snapshot, never straight from SwiftData. Incoming changes (sync,
/// imports, App Intents) can then wait until the child is not mid-tap, and a slow fetch never
/// delays a tap.
struct BoardSnapshot: Equatable {
    struct Cell: Equatable, Identifiable {
        var id: UUID
        var label: String
        var spokenText: String
        var function: TileFunction?
        var colorHex: String?
        var symbol: String?
        var image: CGImage?
        var linkedBoardID: UUID?
        var linkedBoardExists: Bool
        /// Key of the decoded recording, if the parent recorded this phrase. Changes when re-recorded.
        var recordingKey: String?

        static func == (a: Cell, b: Cell) -> Bool {
            a.id == b.id && a.label == b.label && a.spokenText == b.spokenText && a.function == b.function
                && a.colorHex == b.colorHex && a.symbol == b.symbol && a.image === b.image
                && a.linkedBoardID == b.linkedBoardID && a.linkedBoardExists == b.linkedBoardExists
                && a.recordingKey == b.recordingKey
        }
    }

    var boardID: UUID
    var name: String
    var rows: Int
    var columns: Int
    var isHome: Bool
    /// `cells[row][column]`: nil is an empty or hidden slot. Hidden tiles keep their slot.
    var cells: [[Cell?]]
}

@MainActor
@Observable
final class AppModel {
    enum Mode: Equatable { case child, parent }

    private(set) var container: ModelContainer
    var context: ModelContext { container.mainContext }
    let settings: DeviceSettings
    let speech: SpeechService
    let history: SpeechHistory
    /// iCloud sync status for the parent (Setup & sharing).
    let sync = SyncMonitor()
    /// Guesses what's in a new tile photo (Vision, on this device). UI tests swap in a fake.
    @ObservationIgnored var objectClassifier: any ObjectClassifying = VisionObjectClassifier()
    /// UI tests: the "What's this?" camera shows a still picture instead of a real camera (-fakeCamera).
    @ObservationIgnored var usesFakeCamera = false

    private(set) var snapshot: BoardSnapshot?
    private(set) var currentBoardID: UUID?
    var mode: Mode = .child {
        didSet {
            if mode == .parent {
                stopFinding()
                editPath = []
                editingBoardID = currentBoardID
                showNextPendingChange()
            } else if oldValue == .parent {
                // Leaving parent mode: show the latest edits right away (the child isn't tapping yet).
                rebuildSnapshot()
            }
        }
    }
    /// The board shown in the parent editor.
    var editingBoardID: UUID?
    /// Folders opened while editing, so "Back" returns to the board you came from.
    var editPath: [UUID] = []

    /// Jumps the editor to a board (from a menu or the board list). Forgets the folder path.
    func editBoard(_ id: UUID?) {
        editPath = []
        editingBoardID = id
    }

    /// Opens a folder in the editor, remembering where we came from.
    func openFolderInEditor(_ id: UUID) {
        guard id != editingBoardID else { return }
        if let current = editingBoardID ?? homeBoardID { editPath.append(current) }
        editingBoardID = id
    }

    func backInEditor() {
        editingBoardID = editPath.popLast()
    }

    // MARK: Board area

    /// The space the child's board grid last had on screen, and the editor's grid.
    var childBoardArea: CGSize = .zero
    var editorBoardArea: CGSize = .zero
    /// The child's board area, or the editor's until the child's board has been shown. The grid size
    /// picker and the editor's "Scrolls below here" line use it.
    var boardArea: CGSize { childBoardArea != .zero ? childBoardArea : editorBoardArea }

    /// True until a parent finishes first-run setup.
    var needsFirstRun: Bool
    @ObservationIgnored private(set) lazy var store = BoardStore(context: context)
    @ObservationIgnored private var remoteChangeObserver: NSObjectProtocol?

    // MARK: iCloud sync

    /// Turns iCloud sync on or off (parent action). Re-opens the same store with or without CloudKit.
    func setICloudSync(_ on: Bool) {
        settings.iCloudSyncEnabled = on
        // The old store's undo steps can't apply to the new one. Detach them first, and keep the old
        // container alive: freeing it while its undo manager has an open run-loop group crashes SwiftData.
        store.clearUndo()
        retiredContainers.append(container)
        container = Persistence.makeContainer(iCloud: on)
        store = BoardStore(context: container.mainContext)
        observeRemoteChanges()
        if on { SyncResolver.resolve(in: context) }
        editBoard(nil)
        goHome()
    }

    @ObservationIgnored private var retiredContainers: [ModelContainer] = []

    var iCloudActive: Bool { Persistence.activeMode == .iCloud }

    /// When another device's changes arrive: repair conflicts (never moving tiles), then refresh the
    /// child's board only once they haven't touched it for a moment.
    func observeRemoteChanges() {
        if let remoteChangeObserver { NotificationCenter.default.removeObserver(remoteChangeObserver) }
        remoteChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                SyncResolver.resolve(in: self.context)
                self.scheduleSnapshotRefresh()
            }
        }
    }

    /// An import waiting for the parent's preview (Merge / Replace everything).
    var pendingImport: PendingImport? {
        didSet {
            // The parent decided (applied or cancelled) on a queued change: drop it, show the next one.
            if pendingImport == nil, let done = oldValue?.queueFile {
                PendingChanges.remove(done)
                showNextPendingChange()
            }
        }
    }

    /// A file still being read and checked in the background. The sheet shows "Checking…" until its
    /// preview is ready. If the file can't be imported, it stays to show why (`importError`).
    private(set) var checkingImport: ImportCheck?
    @ObservationIgnored private var importCheckTask: Task<Void, Never>?

    /// What the import sheet shows, if anything.
    var importStage: ImportStage? {
        if let checkingImport { return .checking(checkingImport) }
        return pendingImport.map { .ready($0) }
    }

    /// Where Shortcuts and Siri queue their changes (tests use their own folder).
    @ObservationIgnored var pendingChangesFolder = PendingChanges.directory

    /// Changes queued by Shortcuts/Siri surface one at a time, only in parent mode.
    func showNextPendingChange() {
        guard mode == .parent, pendingImport == nil, checkingImport == nil,
              let url = PendingChanges.all(in: pendingChangesFolder).first else { return }
        checkImport(ImportCheck(fileName: PendingChanges.displayName(url), queueFile: url)) { try await $0.prepare(url: url) }
    }
    var importError: String?
    /// The import that just finished, for the editor's banner (cleared when the parent closes it).
    var lastImport: ImportReport?
    /// True while a sheet (Setup & sharing) shows the import preview itself; the root view waits.
    var importHostedBySheet = false
    /// True while stored SVG pictures are being turned into JPEGs.
    @ObservationIgnored var isConvertingSVGs = false

    /// Every way a file arrives (Files, AirDrop, "Open in Hum", drag and drop) ends here. Nothing
    /// changes until the parent sees the preview, and the preview only shows in parent mode.
    func requestImport(url: URL) {
        checkImport(ImportCheck(fileName: url.lastPathComponent)) { try await $0.prepare(url: url) }
    }

    /// Reads and checks a file in the background (a big one takes a few seconds), then shows its preview.
    /// The child's board keeps working meanwhile. A newer file replaces one still being checked.
    func checkImport(_ check: ImportCheck, prepare: @escaping @MainActor (ImportService) async throws -> PendingImport) {
        importCheckTask?.cancel()
        importError = nil
        checkingImport = check
        importCheckTask = Task {
            do {
                var pending = try await prepare(ImportService(model: self))
                try Task.checkCancellation()
                pending.id = check.id
                pending.fileName = check.fileName
                pending.queueFile = check.queueFile
                checkingImport = nil
                pendingImport = pending
            } catch {
                // Cancelled: whoever cancelled it has already moved on.
                guard !Task.isCancelled else { return }
                if let queued = check.queueFile {
                    checkingImport = nil
                    PendingChanges.remove(queued)  // a broken queued file must not block the others
                    showNextPendingChange()
                } else {
                    // The sheet stays open to say why: an alert can't show while a sheet is closing.
                    importError = friendlyMessage(for: error)
                }
            }
        }
    }

    /// The parent cancelled while the file was being checked (or closed why it couldn't be imported).
    /// Nothing has changed.
    func cancelImportCheck() {
        guard let check = checkingImport else { return }
        importCheckTask?.cancel()
        checkingImport = nil
        // Like cancelling a queued change's preview: it's dropped and the next one shows.
        if let queued = check.queueFile {
            PendingChanges.remove(queued)
            showNextPendingChange()
        }
    }

    /// Waits until no file is being checked (tests).
    func waitForImportCheck() async {
        while let task = importCheckTask {
            await task.value
            if task == importCheckTask { return }
        }
    }

    /// A file sent from a nearby device (Share & sync → Receive). Same checks and preview as any file.
    func requestImport(data: Data, fileName: String) {
        checkImport(ImportCheck(fileName: fileName)) { try await $0.prepare(data: data, fileName: fileName) }
    }

    /// Last time the child touched a tile. Snapshot refreshes from outside wait for a quiet moment.
    @ObservationIgnored private var lastTouch = Date.distantPast
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    /// Decoded images, keyed by tile ID + byte count, so redraws don't decode again.
    @ObservationIgnored private var imageCache: [String: CGImage] = [:]
    #if os(iOS)
    @ObservationIgnored private let haptic = UIImpactFeedbackGenerator(style: .light)
    #endif

    init(container: ModelContainer, settings: DeviceSettings = DeviceSettings(), history: SpeechHistory = SpeechHistory()) {
        self.container = container
        self.settings = settings
        self.history = history
        self.speech = SpeechService(voice: nil)
        self.needsFirstRun = !settings.hasCompletedSetup
        applySpeechSettings()
    }

    // MARK: Launch

    func launch() {
        Task { await upgradeVoiceIfBetterInstalled() }
        speech.start()
        observeRemoteChanges()
        observeVoiceChanges()
        if !needsFirstRun, ((try? context.fetchCount(FetchDescriptor<Board>())) ?? 0) == 0 {
            // Every board was deleted outside first run: never leave the child with nothing.
            try? loadStarterBoard()
        }
        goHome()
        // Pictures saved as SVG (older builds, or synced from another device) become JPEGs.
        Task { await ImportService.renderImportedSVGs(self) }
        // Files an earlier run left in the temporary folder, and backups beyond the ones kept. Off the
        // main actor; anything this run makes from now on is newer than `started` and stays.
        let started = Date.now
        Task.detached(priority: .utility) { HumTemporaryFiles.cleanUpAtLaunch(startedAt: started) }
    }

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

    @ObservationIgnored private var voicesObserver: NSObjectProtocol?

    /// When a parent downloads a better voice in system Settings, use it right away.
    private func observeVoiceChanges() {
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.upgradeVoiceIfBetterInstalled() }
        }
    }

    /// The voice "Device default" uses, once `upgradeVoiceIfBetterInstalled` has found it. Until then
    /// tiles speak in the system voice.
    private(set) var defaultVoiceIdentifier: String?

    /// "Device default" follows the best installed voice; a chosen voice moves to its Premium/Enhanced
    /// version of the same name when one appears. Clips are re-rendered for the new voice. The lookup
    /// runs off the main actor: right after a reboot Apple's speech service can take many seconds to
    /// answer, and asking it at launch left a blank screen.
    func upgradeVoiceIfBetterInstalled() async {
        let chosen = settings.voiceIdentifier
        // Tiles speak in the system voice meanwhile, so this can wait a long time. No answer at all:
        // keep the system voice until the next voice change notice.
        guard let found = await VoiceCatalog.lookUp(within: .seconds(60), {
            (VoiceCatalog.defaultIdentifier(), chosen.flatMap { VoiceCatalog.upgrade(for: $0)?.identifier })
        }) else { return }
        let (best, better) = found
        defaultVoiceIdentifier = best
        // The parent may have picked another voice while Hum was looking.
        if let better, settings.voiceIdentifier == chosen { settings.voiceIdentifier = better }
        let before = speech.voice
        applySpeechSettings()
        if speech.voice != before { rebuildSnapshot() }
    }

    func applySpeechSettings() {
        speech.update(voice: .init(
            identifier: settings.voiceIdentifier ?? defaultVoiceIdentifier ?? "",
            rate: settings.rate, pitch: settings.pitch, volume: settings.volume))
        switch settings.retrigger {
        case .restart: speech.retrigger = .restart
        case .finish: speech.retrigger = .finish
        case .overlap: speech.retrigger = .overlap
        }
    }

    // MARK: Navigation

    /// Boards the child opened on the way to the current one, for the Back button. Home clears it.
    private(set) var boardPath: [UUID] = []
    var canGoBack: Bool { !boardPath.isEmpty }

    var homeBoardID: UUID? {
        let boards = (try? context.fetch(FetchDescriptor<Board>())) ?? []
        return (boards.first(where: \.isHome) ?? boards.sorted { $0.createdAt < $1.createdAt }.first)?.id
    }

    func goHome() {
        boardPath = []
        show(boardID: homeBoardID)
    }

    /// Opens a folder's board, remembering where we came from.
    func open(boardID: UUID) {
        guard boardID != currentBoardID else { return }
        if let current = currentBoardID {
            // Opening a board that is already on the path (a loop of links) goes back to it instead
            // of growing the path forever.
            if let index = boardPath.firstIndex(of: boardID) {
                boardPath.removeSubrange(index...)
            } else {
                boardPath.append(current)
            }
        }
        if boardID == homeBoardID { boardPath = [] }
        show(boardID: boardID)
    }

    func goBack() {
        guard let previous = boardPath.popLast() else { return goHome() }
        show(boardID: previous)
    }

    func show(boardID: UUID?) {
        currentBoardID = boardID
        rebuildSnapshot()
    }

    // MARK: Taps

    /// Called from the touch handler. Sound first, everything else after.
    func tap(_ cell: BoardSnapshot.Cell, tapTime: UInt64) {
        lastTouch = .now
        if cell.id == finderRoute?.last?.tileID { stopFinding() }
        // A silent folder tile (no phrase, no recording) just opens its board.
        if !cell.spokenText.isEmpty || cell.recordingKey != nil {
            speech.speak(cell.spokenText, recordingID: cell.recordingKey, tapTime: tapTime)
            history.add(label: cell.label, spokenText: cell.spokenText, function: cell.function, colorHex: cell.colorHex,
                        tileID: cell.id)
            if settings.sentenceStrip { strip.append(cell) }
        }
        #if os(iOS)
        if settings.haptics { haptic.impactOccurred(intensity: 0.5) }
        #endif
        if let link = cell.linkedBoardID, cell.linkedBoardExists {
            open(boardID: link)
        } else if settings.returnHomeAfterFolderTap, canGoBack {
            goHome()
        }
    }

    func noteTouch() { lastTouch = .now }

    /// The child tapped a word the "What's this?" camera guessed. It speaks and goes into history like a
    /// tile, but it isn't a tile: no board, sentence strip or folder changes.
    func sayGuess(_ word: String, tapTime: UInt64 = mach_absolute_time()) {
        lastTouch = .now
        let text = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        speech.speak(text, tapTime: tapTime)
        history.add(label: text, spokenText: text, function: nil, colorHex: nil)
    }

    // MARK: Word finder

    /// The way to a tile the child looked up. The next thing to press glows; nothing speaks or moves.
    private(set) var finderRoute: [WordFinder.Step]?
    /// What the child is looking for, shown next to the finder button.
    private(set) var finderTarget: String?
    /// A tile the editor shows with a ring for a moment, after Find.
    var editorHighlightID: UUID?

    func startFinding(_ result: WordFinder.Result) {
        guard let route = result.route, !route.isEmpty else { return }
        finderRoute = route
        finderTarget = result.label
    }

    func stopFinding() {
        finderRoute = nil
        finderTarget = nil
    }

    /// Where the child should press next for the word finder.
    enum FinderHint: Equatable { case tile(UUID), home, back }

    var finderHint: FinderHint? {
        guard let route = finderRoute, let snapshot else { return nil }
        guard let step = route.first(where: { $0.boardID == snapshot.boardID }) else { return .home }
        return snapshot.cells.joined().contains(where: { $0?.id == step.tileID }) ? .tile(step.tileID) : nil
    }

    /// Opens a found tile or board in the editor and rings the tile.
    func showInEditor(_ result: WordFinder.Result) {
        editBoard(result.boardID)
        guard result.kind == .tile else { return }
        editorHighlightID = result.id
    }

    // MARK: Shortcuts and Siri

    /// Says a tile's phrase from outside the board (Shortcuts, Siri, the Action button). It works in
    /// parent mode too: a phrase is never held back behind the grown-up gate.
    func say(tileID: UUID) async -> Bool {
        guard let tile = fetchTile(tileID) else { return false }
        let key = tile.audioData.map { Self.recordingKey(tile.id, $0) }
        guard !tile.spokenText.isEmpty || key != nil else { return false }
        if let key, let audio = tile.audioData { await speech.loadRecording(id: key, data: audio) }
        lastTouch = .now
        speech.start()
        speech.speak(tile.spokenText, recordingID: key)
        history.add(label: tile.label, spokenText: tile.spokenText, function: tile.function, colorHex: tile.colorHex,
                    tileID: tile.id)
        return true
    }

    /// Says a phrase that isn't a tile (CarPlay's About me card). It goes into history like a tile.
    func say(phrase: String) {
        let text = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lastTouch = .now
        speech.start()
        speech.speak(text)
        history.add(label: text, spokenText: text, function: nil, colorHex: nil)
    }

    /// Says a history entry again from outside the board (CarPlay's Say again): the tile's recording if
    /// it has one, else the words. Like the history box, it doesn't add another entry.
    func sayAgain(_ entry: SpeechHistory.Entry) async {
        lastTouch = .now
        speech.start()
        if let id = entry.tileID, let tile = fetchTile(id), let audio = tile.audioData, tile.spokenText == entry.spokenText {
            let key = Self.recordingKey(tile.id, audio)
            await speech.loadRecording(id: key, data: audio)
            speech.speak(entry.spokenText, recordingID: key)
        } else {
            speech.speak(entry.spokenText)
        }
    }

    /// Shows a board from Shortcuts or Siri. While a grown-up is editing, the editor jumps to it instead.
    func showFromShortcut(boardID: UUID) -> Bool {
        guard !needsFirstRun, fetchBoard(boardID) != nil else { return false }
        if mode == .parent {
            editBoard(boardID)
        } else {
            open(boardID: boardID)
        }
        return true
    }

    func fetchTile(_ id: UUID) -> Tile? {
        var descriptor = FetchDescriptor<Tile>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    // MARK: Snapshots

    /// Rebuilds the snapshot now (navigation, leaving parent mode).
    func rebuildSnapshot() {
        guard let id = currentBoardID,
              let board = fetchBoard(id) else {
            // The board was deleted (e.g. "Replace everything" on another device): go Home instead of
            // leaving the child with an empty screen.
            if let home = homeBoardID, home != currentBoardID, fetchBoard(home) != nil {
                boardPath = []
                show(boardID: home)
            } else {
                snapshot = nil
            }
            return
        }
        let allBoardIDs = Set(((try? context.fetch(FetchDescriptor<Board>())) ?? []).map(\.id))
        let (rows, columns) = (board.rows, board.columns)
        var cells = [[BoardSnapshot.Cell?]](repeating: [BoardSnapshot.Cell?](repeating: nil, count: columns), count: rows)
        var recordings: [(id: String, data: Data)] = []
        for tile in board.placedTiles where !tile.isHidden {
            guard let r = tile.row, let c = tile.column, r < rows, c < columns, cells[r][c] == nil else { continue }
            let key = tile.audioData.map { Self.recordingKey(tile.id, $0) }
            if let key, let audio = tile.audioData { recordings.append((key, audio)) }
            cells[r][c] = BoardSnapshot.Cell(
                id: tile.id, label: tile.label, spokenText: tile.spokenText, function: tile.function,
                colorHex: tile.colorHex, symbol: tile.symbol, image: image(for: tile),
                linkedBoardID: tile.linkedBoardID,
                linkedBoardExists: tile.linkedBoardID.map(allBoardIDs.contains) ?? false,
                recordingKey: key)
        }
        snapshot = BoardSnapshot(boardID: board.id, name: board.name, rows: rows, columns: columns, isHome: board.isHome,
                                 cells: cells)
        speech.prepareRecordings(recordings)
        prerender(board)
    }

    /// For changes that arrive from outside (sync, App Intents): wait until the child has not touched
    /// the screen for 2 seconds, then refresh. Tiles never change under a finger.
    func scheduleSnapshotRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor in
            while Date.now.timeIntervalSince(lastTouch) < 2 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            rebuildSnapshot()
        }
    }

    /// Current board first, then the boards one link away.
    private func prerender(_ board: Board) {
        let tiles = board.placedTiles.filter { !$0.isHidden }
        speech.prepare(tiles.map(\.spokenText))
        for linkID in Set(tiles.compactMap(\.linkedBoardID)) {
            if let linked = fetchBoard(linkID) {
                speech.prepare(linked.placedTiles.filter { !$0.isHidden }.map(\.spokenText))
            }
        }
    }

    func fetchBoard(_ id: UUID) -> Board? {
        var descriptor = FetchDescriptor<Board>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Tile ID + size + a cheap content hash, so a new recording never plays the old one.
    static func recordingKey(_ id: UUID, _ data: Data) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in data.prefix(4096) { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return "\(id.uuidString)-\(data.count)-\(hash)"
    }

    // MARK: Sentence strip (off by default; for NLA Stage 3+)

    /// Tiles tapped while the strip is on. Each tile still speaks on its own when tapped.
    var strip: [BoardSnapshot.Cell] = []

    func speakStrip() {
        guard !strip.isEmpty else { return }
        lastTouch = .now
        speech.speak(strip.map(\.spokenText).filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// Says a history entry again (tapping it in the history box).
    func replay(_ entry: SpeechHistory.Entry) {
        lastTouch = .now
        speech.speak(entry.spokenText)
    }

    func clearStrip() { strip.removeAll() }

    /// Decodes a tile photo at display size (≤ 512 px) once and caches it.
    private func image(for tile: Tile) -> CGImage? {
        guard let data = tile.imageData else { return nil }
        let key = "\(tile.id)-\(data.count)"
        if let cached = imageCache[key] { return cached }
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
        ]
        var image = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
        #if os(macOS)
        // An SVG still waiting to be converted (see `ImportService.renderImportedSVGs`).
        if image == nil, ImageProcessing.isSVG(data) { image = ImageProcessing.rasterizeSVG(data) }
        #endif
        imageCache[key] = image
        return image
    }
}
