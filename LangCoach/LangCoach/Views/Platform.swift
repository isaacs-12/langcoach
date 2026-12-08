import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Small shims over the places SwiftUI differs between macOS and iOS, so the
/// feature views stay free of `#if os(...)`.

enum AppInfo {
    /// GitHub repository the app is released from.
    static let repo = "isaacs-12/langcoach"
    static var repoURL: URL { URL(string: "https://github.com/\(repo)")! }
    /// docs/PRIVACY.md — also the Privacy Policy URL in App Store Connect.
    static var privacyURL: URL { URL(string: "https://github.com/\(repo)/blob/main/docs/PRIVACY.md")! }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    /// "Mac", "iPhone" or "iPad" — for copy like "runs on this iPhone", and what a
    /// free Lang Coach Cloud sign-up tells the server (not the device's name, which
    /// may include the owner's).
    @MainActor
    static var deviceKind: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// A human-readable name for this device, used to label its cloud token.
    @MainActor
    static var deviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }
}

/// App-level navigation that any view can drive: jump to a section, open
/// Settings. One instance lives in the environment.
@MainActor
@Observable
final class AppNavigator {
    var section: AppSection = .today
    /// Set to present Settings (a sheet on iOS; the Settings window on macOS).
    var showingSettings = false
    /// Set to present the Library's sync sources panel.
    var showingSources = false
    /// Set to open the Korean check (developer mode): a window on macOS, a sheet on iOS.
    var showingKoreanCheck = false

    /// A note to reveal in the Library; consumed (set back to nil) by `LibraryView`.
    var revealNote: StudyDocument?
    /// A deck to reveal in Flashcards; consumed (set back to nil) by `FlashcardsView`.
    var revealDeck: Deck?
    /// Bumped by `show(_:)` so a Mac main window comes forward when the request
    /// came from another window (e.g. a note reader).
    private(set) var revealCount = 0

    func open(_ section: AppSection) { self.section = section }

    /// Opens a lesson in the Library.
    func show(_ note: StudyDocument) {
        revealNote = note
        section = .library
        revealCount += 1
    }

    /// Opens a deck in Flashcards.
    func show(_ deck: Deck) {
        revealDeck = deck
        section = .flashcards
        revealCount += 1
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

@MainActor
enum Haptics {
    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func failure() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    static func tap() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

extension Color {
    /// A document-like "paper" surface for reading notes.
    static var paper: Color {
        #if os(macOS)
        return Color(nsColor: .textBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }
}

extension View {
    /// Sheets need an explicit size on macOS; on iOS they size themselves.
    @ViewBuilder
    func sheetFrame(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        self
        #endif
    }

    /// Text-link look for secondary buttons (`.link` is macOS-only).
    @ViewBuilder
    func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// Minimum window-content size (macOS only).
    @ViewBuilder
    func macMinFrame(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }

    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Inline title only while `inline` is true (e.g. inside a chat thread).
    @ViewBuilder
    func inlineNavigationTitle(_ inline: Bool) -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(inline ? .inline : .automatic)
        #else
        self
        #endif
    }

    /// For fields where the learner types Korean or a precise answer: no
    /// auto-capitalization and no autocorrect "fixing" what they wrote.
    @ViewBuilder
    func answerInput() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// An icon-only menu without the macOS pull-down button chrome.
    @ViewBuilder
    func plainMenu() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        #else
        self
        #endif
    }

    @ViewBuilder
    func numberPadInput() -> some View {
        #if os(iOS)
        keyboardType(.numbersAndPunctuation)
        #else
        self
        #endif
    }

    @ViewBuilder
    func urlInput() -> some View {
        #if os(iOS)
        keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// Presents a focused practice session: full screen on iOS (so an
    /// accidental swipe can't dismiss it mid-review), a sheet on macOS.
    @ViewBuilder
    func sessionCover<Item: Identifiable, Content: View>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}

/// A "Done"/close button row for sheets, placed where each platform expects it.
struct SheetCloseToolbar: ViewModifier {
    var title: String = "Done"
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(title) { dismiss() }
            }
        }
    }
}

extension View {
    func sheetCloseButton(_ title: String = "Done") -> some View {
        modifier(SheetCloseToolbar(title: title))
    }
}

/// A gear button in the navigation bar on iOS, where there is no Settings
/// menu item. No-op on macOS (⌘, and the sidebar footer cover it).
private struct SettingsToolbarButton: ViewModifier {
    @Environment(AppNavigator.self) private var navigator

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    navigator.showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    func settingsToolbarButton() -> some View { modifier(SettingsToolbarButton()) }
}

// MARK: - Adaptive layout

private struct ColumnSelectionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True when a list sits beside its detail pane (Mac, or a wide iPad
    /// window), so rows should *select* rather than *push*.
    var columnSelection: Bool {
        get { self[ColumnSelectionKey.self] }
        set { self[ColumnSelectionKey.self] = newValue }
    }
}

/// Chooses between a side-by-side and a stacked layout from the space actually
/// available — not the device type — so the same screen is right on an iPhone,
/// a full-screen iPad, and an iPad window squeezed by Split View or Slide Over,
/// and re-flows live as the window is resized. Always "wide" on macOS.
struct WidthReader<Content: View>: View {
    var threshold: CGFloat = 700
    @ViewBuilder var content: (_ isWide: Bool) -> Content

    var body: some View {
        #if os(macOS)
        content(true).environment(\.columnSelection, true)
        #else
        GeometryReader { proxy in
            let wide = proxy.size.width >= threshold
            content(wide)
                .environment(\.columnSelection, wide)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        #endif
    }
}

/// A list column beside a detail pane: a draggable `HSplitView` on macOS, a
/// fixed-width column on iPad.
struct ColumnSplit<Sidebar: View, Detail: View>: View {
    var sidebarWidth: CGFloat = 320
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        #if os(macOS)
        HSplitView {
            sidebar().frame(minWidth: 230, idealWidth: sidebarWidth, maxWidth: 400)
            detail().frame(minWidth: 360, maxWidth: .infinity)
        }
        #else
        HStack(spacing: 0) {
            sidebar().frame(width: sidebarWidth)
            Divider()
            detail().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #endif
    }
}

// MARK: - Word lookup presentation

extension View {
    /// How a word's definition is presented. A popover anchored to the word where
    /// there's room (Mac, iPad); on iPhone a short bottom sheet, because an arrow
    /// popover there gets squeezed between the word and the keyboard and clips
    /// its top off.
    func wordLookupPresentation() -> some View {
        #if os(iOS)
        self.frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 8)
            .presentationCompactAdaptation(.sheet)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        #else
        self
        #endif
    }

    /// A fixed width for popover cards, which size to their content; on iOS the
    /// same card fills a sheet's width when presented as one.
    func popoverCardWidth(_ width: CGFloat) -> some View {
        #if os(macOS)
        self.frame(width: width, alignment: .leading)
        #else
        self.frame(idealWidth: width, maxWidth: .infinity, alignment: .leading)
        #endif
    }
}

extension View {
    /// Brings this view's window to the front whenever `trigger` changes — so a
    /// link followed from another window (a Mac note reader) lands in sight.
    /// Nothing to do on iOS, where the app has one window in view.
    @ViewBuilder
    func bringsWindowForward<T: Equatable>(on trigger: T) -> some View {
        #if os(macOS)
        background(WindowFronter(trigger: trigger))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct WindowFronter<T: Equatable>: NSViewRepresentable {
    let trigger: T

    final class Coordinator { var last: T? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.last = trigger
        return NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.last != trigger else { return }
        context.coordinator.last = trigger
        guard let window = view.window, !window.isKeyWindow else { return }
        window.makeKeyAndOrderFront(nil)
    }
}
#endif
