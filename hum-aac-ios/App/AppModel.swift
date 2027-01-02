// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import AVFoundation
import Observation
import SwiftData
import CoreData
import HumConfig
#if os(iOS)
import UIKit
#endif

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
    /// The space between tiles on the child's board: tighter on iPhone than in the editor.
    var childBoardSpacing: CGFloat = Theme.gridSpacing
    /// The space between tiles that goes with `boardArea`.
    var boardSpacing: CGFloat { childBoardArea != .zero ? childBoardSpacing : Theme.gridSpacing }
    /// The most columns that fit on the child's board at a usable tile size.
    var fittingColumns: Int { GridMetrics.maxColumns(across: boardArea.width, spacing: boardSpacing) }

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
        sync.forgetUnfinishedImport()
        if on { SyncResolver.resolve(in: context, positions: false) }
        schedulePositionRepair()
        editBoard(nil)
        goHome()
    }

    @ObservationIgnored private var retiredContainers: [ModelContainer] = []

    var iCloudActive: Bool { Persistence.activeMode == .iCloud }

    /// When another device's changes arrive: repair conflicts (never moving tiles), then refresh the
    /// child's board only once they haven't touched it for a moment.
    ///
    /// These notices come in bursts while iCloud downloads, and Hum's own saves post them too (two per
    /// save). Repairing reads every tile, so all the notices within a second share one repair.
    func observeRemoteChanges() {
        if let remoteChangeObserver { NotificationCenter.default.removeObserver(remoteChangeObserver) }
        remoteChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleConflictRepair()
                self?.schedulePositionRepair()
            }
        }
        sync.onImportFinished = { [weak self] in
            guard let self, positionsNeedRepair else { return }
            schedulePositionRepair()
        }
    }

    /// Set while changes from outside are waiting to be repaired.
    @ObservationIgnored private var conflictRepair: Task<Void, Never>?

    private func scheduleConflictRepair() {
        // One is already waiting, and it will see this change too.
        guard conflictRepair == nil else { return }
        conflictRepair = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }  // `repairConflictsIfWaiting` already did it
            repairConflictsIfWaiting()
            scheduleSnapshotRefresh()
        }
    }

    /// How long iCloud must be quiet before tiles that clash are repaired (tests make it shorter).
    @ObservationIgnored var positionRepairDelay: Duration = .seconds(30)
    /// Set while tiles may clash and nobody has looked yet.
    @ObservationIgnored private var positionsNeedRepair = false
    @ObservationIgnored private var positionRepair: Task<Void, Never>?

    /// Repairs tiles that clash or sit outside the grid, once no change has arrived for
    /// `positionRepairDelay` and no download is unfinished. Every new change starts the wait again.
    /// Meanwhile the child's board shows one of two tiles in a spot, and the other isn't lost.
    private func schedulePositionRepair() {
        positionsNeedRepair = true
        positionRepair?.cancel()
        let (delay, start) = (positionRepairDelay, ContinuousClock.now)
        positionRepair = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            // Hum was in the background meanwhile: iCloud needs time to go on first.
            guard ContinuousClock.now - start < delay + .seconds(5) else { return schedulePositionRepair() }
            // `onImportFinished` starts this again.
            guard !sync.importUnfinished else { return }
            positionsNeedRepair = false
            if !SyncResolver.resolve(in: context).isEmpty { scheduleSnapshotRefresh() }
        }
    }

    /// Repairs now instead of later. Called before a board shows, so the child never sees two Homes.
    /// Tiles that clash wait for `schedulePositionRepair`.
    private func repairConflictsIfWaiting() {
        guard let waiting = conflictRepair else { return }
        waiting.cancel()
        conflictRepair = nil  // a change that arrives from here on gets its own repair
        SyncResolver.resolve(in: context, positions: false)
    }

    // MARK: Imports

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
    /// Set when more SVG pictures may have arrived during that.
    @ObservationIgnored var needsAnotherSVGCheck = false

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
    @ObservationIgnored private let photos = TilePhotoCache()

    /// The decoded photo of a scene, for the editor.
    func scenePhoto(for board: Board) -> CGImage? { photos.scenePhoto(for: board) }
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
        // Hum may have closed last time before it could repair tiles that clash.
        if iCloudActive { schedulePositionRepair() }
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
        // Old speech files, once the phrases on Home and the boards it opens have loaded (so they count as used).
        Task { [speech] in
            try? await Task.sleep(for: .seconds(30))
            await speech.waitUntilIdle()
            let clips = speech.cache
            Task.detached(priority: .background) { clips.prune() }
        }
    }

    // MARK: Voice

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
        speech.update(pronunciations: settings.pronunciations)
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

    /// The Home board, or the oldest board if none is marked as Home.
    var homeBoardID: UUID? {
        var home = FetchDescriptor<Board>(predicate: #Predicate { $0.isHome })
        home.fetchLimit = 1
        if let board = try? context.fetch(home).first { return board.id }
        var oldest = FetchDescriptor<Board>(sortBy: [SortDescriptor(\.createdAt)])
        oldest.fetchLimit = 1
        return try? context.fetch(oldest).first?.id
    }

    func goHome() {
        repairConflictsIfWaiting()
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
        speech.wake()  // the next tap probably speaks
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

    func noteTouch() {
        lastTouch = .now
        speech.wake()
    }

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

    /// Says a history entry again from outside the board (CarPlay's Say again), and returns once it plays.
    func sayAgain(_ entry: SpeechHistory.Entry) async {
        speech.start()
        await replay(entry)?.value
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
        repairConflictsIfWaiting()
        linkedPrerender?.cancel()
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
        // Read the tiles once: SwiftData can go back to the store every time a board is asked for them.
        var tiles = board.placedTiles.filter { !$0.isHidden }
        // A photo that can't be read, or that has nothing to tap, would leave the child without words: such a
        // scene shows as a grid.
        var scene: BoardSnapshot.Scene?
        if board.showsOnlyAreas, let photo = photos.scenePhoto(for: board) {
            scene = .init(photo: photo, showsOutlines: !board.hideOutlines)
            tiles.removeAll { $0.area == nil }
        }
        let linkedIDs = existingBoards(Set(tiles.compactMap(\.linkedBoardID)))
        // A scene doesn't show the tiles' own pictures.
        let images = scene == nil ? photos.images(for: tiles) : [CGImage?](repeating: nil, count: tiles.count)
        let (rows, columns) = (board.rows, board.columns)
        var cells = [[BoardSnapshot.Cell?]](repeating: [BoardSnapshot.Cell?](repeating: nil, count: columns), count: rows)
        var recordings: [(id: String, data: Data)] = []
        for (tile, image) in zip(tiles, images) {
            guard let r = tile.row, let c = tile.column, r >= 0, c >= 0, r < rows, c < columns, cells[r][c] == nil else { continue }
            var key: String?
            if let audio = tile.audioData {
                let recording = (id: Self.recordingKey(tile.id, audio), data: audio)
                key = recording.id
                recordings.append(recording)
            }
            cells[r][c] = BoardSnapshot.Cell(
                id: tile.id, label: tile.label, spokenText: tile.spokenText, function: tile.function,
                colorHex: tile.colorHex, symbol: tile.symbol, image: image,
                linkedBoardID: tile.linkedBoardID,
                linkedBoardExists: tile.linkedBoardID.map(linkedIDs.contains) ?? false,
                recordingKey: key, area: scene == nil ? nil : tile.area)
        }
        snapshot = BoardSnapshot(boardID: board.id, name: board.name, rows: rows, columns: columns, isHome: board.isHome,
                                 cells: cells, scene: scene)
        speech.prepareRecordings(recordings, onScreen: true)
        // This board's phrases first, then the boards one link away.
        let phrases = tiles.map(\.spokenText)
        speech.prepare(phrases)
        prerenderLinkedBoards(linkedIDs, after: phrases)
    }

    /// Which of these boards exist (a link to a deleted board does nothing).
    private func existingBoards(_ ids: Set<UUID>) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        let found = try? context.fetch(FetchDescriptor<Board>(predicate: #Predicate { ids.contains($0.id) }))
        return Set((found ?? []).map(\.id))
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

    /// Reading the linked boards of the board on screen. The next rebuild cancels it.
    @ObservationIgnored private var linkedPrerender: Task<Void, Never>?

    /// Gets the phrases on linked boards ready. Reading a dozen boards at once would hold up the board the
    /// child just opened, so it reads one at a time, with pauses for drawing and taps.
    private func prerenderLinkedBoards(_ ids: Set<UUID>, after current: [String]) {
        guard !ids.isEmpty else { return }
        let boardID = currentBoardID
        linkedPrerender = Task {
            var linked: [String] = []
            for id in ids {
                try? await Task.sleep(for: .milliseconds(10))
                guard !Task.isCancelled, currentBoardID == boardID else { return }  // the child has moved on
                linked += visiblePhrases(onBoard: id)
            }
            // The speech service takes the first `prepare` of a turn as the board on screen, so name that
            // one again. No `await` between these two.
            speech.prepare(current)
            speech.prepare(linked)
        }
    }

    /// Only the words leave this function: a tile kept during a pause could be deleted meanwhile, and
    /// reading a deleted tile crashes SwiftData.
    private func visiblePhrases(onBoard id: UUID) -> [String] {
        fetchBoard(id)?.placedTiles.filter { !$0.isHidden }.map(\.spokenText) ?? []
    }

    func fetchBoard(_ id: UUID) -> Board? {
        var descriptor = FetchDescriptor<Board>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Tile ID + size + a hash of the whole recording, so a new recording never plays the old one.
    /// It hashes 8 bytes at a time (FNV-1a), which takes microseconds for a phrase.
    static func recordingKey(_ id: UUID, _ data: Data) -> String {
        var hash: UInt64 = 1469598103934665603
        data.withUnsafeBytes { bytes in
            let words = bytes.count / 8
            for i in 0..<words {
                hash = (hash ^ bytes.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) &* 1099511628211
            }
            for byte in bytes[(words * 8)...] { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        }
        return "\(id.uuidString)-\(data.count)-\(hash)"
    }

    // MARK: Sentence strip (off by default; for NLA Stage 3+)

    /// Tiles tapped while the strip is on. Each tile still speaks on its own when tapped.
    var strip: [BoardSnapshot.Cell] = [] {
        didSet { prepareStrip(hadRecording: oldValue.contains { $0.recordingKey != nil }) }
    }
    @ObservationIgnored private var stripPreparation: Task<Void, Never>?

    /// Gets a strip with recordings ready, so a tap on it sounds at once. In a task: the tile tap that
    /// changed the strip doesn't wait for it.
    private func prepareStrip(hadRecording: Bool) {
        stripPreparation?.cancel()
        guard hadRecording || strip.contains(where: { $0.recordingKey != nil }) else { return }
        stripPreparation = Task {
            guard !Task.isCancelled else { return }
            await speech.prepareSentence(stripParts() ?? [])
        }
    }

    /// Says the whole strip: one phrase, or its parts in order if a tile on it has a recording. Returns
    /// the wait if a part wasn't ready yet.
    @discardableResult
    func speakStrip() -> Task<Void, Never>? {
        guard !strip.isEmpty else { return nil }
        lastTouch = .now
        if let parts = stripParts() { return speech.speak(parts) }
        speech.speak(strip.map(\.spokenText).filter { !$0.isEmpty }.joined(separator: " "))
        return nil
    }

    /// The strip as recordings and the words between them (neighbors without a recording are one phrase,
    /// which sounds more natural). Nil if there's no recording to play.
    func stripParts() -> [SpeechService.Part]? {
        var parts: [SpeechService.Part] = []
        var words: [String] = []
        var hasRecording = false
        func endPhrase() {
            if !words.isEmpty { parts.append(.words(words.joined(separator: " "))) }
            words = []
        }
        for cell in strip {
            if cell.recordingKey != nil, let recording = recording(tileID: cell.id, saying: cell.spokenText) {
                endPhrase()
                parts.append(recording)
                hasRecording = true
            } else if !cell.spokenText.isEmpty {
                words.append(cell.spokenText)
            }
        }
        endPhrase()
        return hasRecording ? parts : nil
    }

    /// A tile's recording, if it still has one and its words are still `text` (the tile may have been
    /// changed or deleted since it was tapped).
    private func recording(tileID: UUID, saying text: String) -> SpeechService.Part? {
        guard let tile = fetchTile(tileID), let audio = tile.audioData, tile.spokenText == text else { return nil }
        return .recording(id: Self.recordingKey(tile.id, audio), data: audio, words: text)
    }

    /// Says a history entry again: the tile's recording if it has one, else the words. It doesn't add
    /// another entry. Returns the wait if the recording had to be loaded first.
    @discardableResult
    func replay(_ entry: SpeechHistory.Entry) -> Task<Void, Never>? {
        lastTouch = .now
        if let id = entry.tileID, let recording = recording(tileID: id, saying: entry.spokenText) {
            return speech.speak([recording])
        }
        speech.speak(entry.spokenText)
        return nil
    }

    func clearStrip() { strip.removeAll() }
}
