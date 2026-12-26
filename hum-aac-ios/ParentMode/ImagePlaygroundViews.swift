// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
#if canImport(ImagePlayground)
import ImagePlayground
#endif

/// "Create image": Apple's Image Playground, starting from the tile's words. Only shown on devices that
/// support it. Styles are limited to Apple's own (no outside image services).
struct CreateImageButton: View {
    let action: () -> Void

    var body: some View {
        #if canImport(ImagePlayground)
        if #available(iOS 18.4, macOS 15.4, *) {
            Available(action: action)
        }
        #endif
    }

    #if canImport(ImagePlayground)
    @available(iOS 18.4, macOS 15.4, *)
    private struct Available: View {
        let action: () -> Void
        @Environment(\.supportsImagePlayground) private var supported

        var body: some View {
            if supported {
                Button("Create image…", systemImage: "wand.and.sparkles", action: action)
            }
        }
    }
    #endif
}

struct ImagePlaygroundSheet: ViewModifier {
    @Binding var isPresented: Bool
    let concept: String
    let onImage: (Data) -> Void

    func body(content: Content) -> some View {
        #if canImport(ImagePlayground)
        if #available(iOS 18.4, macOS 15.4, *) {
            content
                .imagePlaygroundSheet(isPresented: $isPresented, concept: concept) { url in
                    if let data = try? Data(contentsOf: url) { onImage(data) }
                }
                .imagePlaygroundGenerationStyle(.illustration, in: [.illustration, .animation, .sketch])
        } else {
            content
        }
        #else
        content
        #endif
    }
}
