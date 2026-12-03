//
//  Appearance.swift
//  SightLine
//  For iOS: light / dark mode setting
//
//  Light / dark mode setting: follow the phone (System), or always Light or
//  Dark. Saved with @AppStorage, so it sticks between launches. AppRootView
//  applies it; AppearancePicker is the control (sign-in screen and the
//  account menu on the home screen).
//

import SwiftUI
import UIKit

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    /// The @AppStorage key, shared by everything that reads the setting.
    static let storageKey = "appearance"

    var id: Self { self }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// Applies the setting to every window, sheets included.
    ///
    /// This sets the window's style instead of using .preferredColorScheme,
    /// because switching .preferredColorScheme back to "follow the phone"
    /// doesn't always take effect until the app restarts.
    func apply() {
        let style: UIUserInterfaceStyle = switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// System / Light / Dark choice for use inside a Menu: as an "Appearance"
/// submenu, or with `inline: true`, as the three options directly.
struct AppearancePicker: View {
    var inline = false
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system

    var body: some View {
        if inline {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    private var picker: some View {
        Picker(selection: $appearance) {
            ForEach(Appearance.allCases) { option in
                Label(option.title, systemImage: option.systemImage).tag(option)
            }
        } label: {
            Label("Appearance", systemImage: appearance.systemImage)
        }
    }
}
