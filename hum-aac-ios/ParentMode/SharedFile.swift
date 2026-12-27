// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UniformTypeIdentifiers

/// An export written to a temporary folder for the share sheet, under its real name
/// ("Hum setup 2026-10-12.hum"), so AirDrop and Messages show that name and Hum opens it on arrival.
nonisolated struct SharedFile: Identifiable, Sendable {
    let url: URL
    var id: URL { url }

    init(data: Data, name: String, in directory: URL = HumTemporaryFiles.directory) throws {
        let folder = try HumTemporaryFiles.makeFolder(prefix: HumTemporaryFiles.exportPrefix, in: directory)
        url = folder.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Writes it off the main actor (a big setup takes a moment).
    static func write(_ data: Data, name: String) async throws -> SharedFile {
        try await Task.detached(priority: .userInitiated) { try SharedFile(data: data, name: name) }.value
    }

    /// Deletes the temporary copy once the share sheet has closed.
    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

#if os(iOS)

/// The system share sheet for one file. `finished` runs when sharing ends, sent or cancelled.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    var finished: () -> Void = {}

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let finished = finished
        controller.completionWithItemsHandler = { _, _, _, _ in finished() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

#if os(macOS)
/// AirDrop on the Mac for one exported file, which is deleted when AirDrop ends (sent, failed or
/// cancelled). AppKit calls the delegate on the main thread.
final class MacAirDrop: NSObject, NSSharingServiceDelegate {
    private let file: SharedFile
    private let service: NSSharingService

    init?(file: SharedFile) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [file.url]) else { return nil }
        self.file = file
        self.service = service
        super.init()
        service.delegate = self
    }

    func start() { service.perform(withItems: [file.url]) }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        file.remove()
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        file.remove()
    }
}
#endif

/// Wraps `.hum` bytes for `fileExporter` (Mac).
nonisolated struct HumFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.humPackage]
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
