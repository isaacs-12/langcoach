import Foundation
#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#endif

/// Small cross-platform shims for the few AppKit/UIKit calls shared code needs,
/// so views and services don't each carry their own `#if os(...)` blocks.
@MainActor
enum Platform {
    /// "Mac" or "iPhone" — for user-facing copy like "runs on this Mac".
    nonisolated static var deviceName: String {
        #if os(macOS)
        return "Mac"
        #else
        return "iPhone"
        #endif
    }

    static func copyToClipboard(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }

    static var clipboardString: String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #else
        return UIPasteboard.general.string
        #endif
    }

    /// Opens a URL in the user's default browser.
    static func openExternally(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

extension PlatformFont {
    var isBold: Bool {
        #if os(macOS)
        fontDescriptor.symbolicTraits.contains(.bold)
        #else
        fontDescriptor.symbolicTraits.contains(.traitBold)
        #endif
    }
}

/// Where the GitHub repo lives — for About links and the OpenRouter referer.
enum AppInfo {
    static let repo = "isaacs-12/langcoach"
}

#if canImport(SwiftUI)
import SwiftUI

extension View {
    /// A fixed size for Mac sheets and windows. iPhone sheets fill the screen, so
    /// it's ignored there.
    func macFrame(width: CGFloat? = nil, height: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        self
        #endif
    }

    /// Text-link look for secondary buttons (`.link` is Mac-only).
    func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// Mac checkbox; a tappable check circle on iPhone (no checkbox style there).
    func checkboxToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        toggleStyle(CheckCircleToggleStyle())
        #endif
    }

    /// Mac radio buttons; a compact menu on iPhone.
    func radioPickerStyle() -> some View {
        #if os(macOS)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.menu)
        #endif
    }

    /// A minimum size for Mac windows; ignored on iPhone.
    func macFrame(minWidth: CGFloat? = nil, minHeight: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(minWidth: minWidth, minHeight: minHeight)
        #else
        self
        #endif
    }
}

#if os(iOS)
struct CheckCircleToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(configuration.isOn ? Theme.accent : .secondary)
                configuration.label
            }
        }
        .buttonStyle(.plain)
    }
}
#endif

/// Opens the app's settings: the Settings window on the Mac, the Settings tab on
/// iPhone (where `ContentView` supplies the action).
struct OpenAppSettingsAction {
    var action: @MainActor () -> Void = {}
    @MainActor func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var openAppSettings = OpenAppSettingsAction()
}
#endif
