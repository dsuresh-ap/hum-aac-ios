// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import PhotosUI

/// Makes a photo scene, or changes the photo of one.
struct ScenePhotoSheet: View {
    struct Request: Identifiable {
        let id = UUID()
        /// The scene whose photo changes. Nil makes a new scene.
        var sceneID: UUID?
        /// The board that gets the folder tile of a new scene.
        var hostID: UUID
    }

    let request: Request
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var photo: Data?
    @State private var preview: CGImage?
    @State private var problem = false
    /// The newest picture the parent chose. A slower, older one is dropped.
    @State private var newest = UUID()
    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showFileImporter = false

    private var isNew: Bool { request.sceneID == nil }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { photo != nil && (!isNew || !trimmedName.isEmpty) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 260)
                            .clipShape(.rect(cornerRadius: 12))
                            .accessibilityElement()
                            .accessibilityLabel("Picture: photo")
                            .accessibilityIdentifier("scenePhotoPreview")
                    }
                    buttons
                    if problem {
                        Text("Hum can't read that picture. Try another one.").font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Photo")
                } footer: {
                    Text(isNew ? "Use a photo of a place your child knows, like the playground or your kitchen. Next, you draw around the things your child can tap."
                         : "The parts keep their places. Check that they still fit the new photo.")
                }
                if isNew {
                    Section {
                        TextField("e.g. Playground", text: $name)
                            .onSubmit { if canSave { save() } }
                            .accessibilityIdentifier("sceneName")
                    } header: {
                        Text("Name")
                    } footer: {
                        Text("Shown on the folder tile and at the top of the folder.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New photo scene" : "Change photo")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .keepsBarWhileScrolling()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave).accessibilityIdentifier("saveScene")
                }
            }
            .interactiveDismissDisabled(photo != nil)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { use(data) } else { problem = true }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { use(data) } else { problem = true }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { if let data = $0 { use(data) } }.ignoresSafeArea()
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(iOS)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take photo", systemImage: "camera") { showCamera = true }
            }
            #endif
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Choose photo", systemImage: "photo.on.rectangle")
            }
            #if os(macOS)
            Button("Choose file…", systemImage: "folder") { showFileImporter = true }
            #endif
            PasteButton(payloadType: ImagePayload.self) { items in
                if let data = items.first?.data { use(data) }
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.small)
        }
        .buttonStyle(.borderless)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .dropDestination(for: ImagePayload.self) { items, _ in
            guard let data = items.first?.data else { return false }
            use(data)
            return true
        }
    }

    /// Gets a picture ready off the main thread: a camera photo is big.
    private func use(_ data: Data) {
        let id = UUID()
        newest = id
        Task {
            let ready = await Task.detached(priority: .userInitiated) { () -> (Data, CGImage)? in
                guard let photo = ImageProcessing.scenePhotoData(from: data),
                      let preview = ImageProcessing.thumbnail(photo, maxPixels: 1024) else { return nil }
                return (photo, preview)
            }.value
            guard newest == id else { return }
            problem = ready == nil
            if let ready { (photo, preview) = ready }
        }
    }

    private func save() {
        guard let photo else { return }
        if let id = request.sceneID {
            if let scene = model.store.board(id) { model.store.setScenePhoto(photo, of: scene) }
            dismiss()
        } else if let host = model.store.board(request.hostID) {
            let scene = model.store.addScene(named: BoardStore.folderName(from: trimmedName), photo: photo, on: host,
                                             columns: model.settings.newBoardColumns)
            dismiss()
            model.openFolderInEditor(scene.id)
        }
    }
}
