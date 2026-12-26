// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// A page-sized sheet where the system supports it (a big iPad); the default size elsewhere.
struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

extension View {
    /// Keeps a sheet's top bar (Cancel, Save, Done) on screen while its form scrolls. On the iPhone Duo's
    /// outer screen, iOS 27.1 shrinks the bar away on any scroll, the keyboard's too, and its buttons go
    /// with it. Put it inside the NavigationStack: outside the stack it does nothing. (A pushed screen's
    /// Back sits beside the bar there, so it stays.)
    func keepsBarWhileScrolling() -> some View { modifier(KeepsBarWhileScrolling()) }
}

private struct KeepsBarWhileScrolling: ViewModifier {
    func body(content: Content) -> some View {
        // Bar minimizing came with the iOS 27 SDK (SwiftUICore 8.0.85.29 is 27.1, like the fold lookup).
        // Older SDKs, like CI's Xcode 26, build without it: their bars never minimize.
        #if os(iOS) && canImport(SwiftUICore, _version: 8.0.85.29)
        if #available(iOS 27.0, *) {
            content.toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
