import SwiftUI
import SwiftData

enum AppSection: String, CaseIterable, Identifiable {
    case library
    case flashcards
    case conversation
    case translate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return "Library"
        case .flashcards: return "Flashcards"
        case .conversation: return "Conversation"
        case .translate: return "Translate"
        }
    }

    var subtitle: String {
        switch self {
        case .library: return "Import & manage notes"
        case .flashcards: return "Study vocab with SRS"
        case .conversation: return "Practice texting"
        case .translate: return "Test your translation"
        }
    }

    var icon: String {
        switch self {
        case .library: return "books.vertical.fill"
        case .flashcards: return "rectangle.on.rectangle.angled.fill"
        case .conversation: return "bubble.left.and.bubble.right.fill"
        case .translate: return "character.book.closed.fill"
        }
    }
}

#if os(macOS)
struct ContentView: View {
    @Environment(Coach.self) private var coach
    @Environment(UpdateChecker.self) private var updater
    @State private var selection: AppSection? = .library
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var developerShortcut = DeveloperModeShortcut.shared

    var body: some View {
        @Bindable var updater = updater
        @Bindable var coach = coach
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .frame(minWidth: 900, minHeight: 600)
        .sheet(isPresented: $coach.isShowingSetup) { AISetupView() }
        .sheet(isPresented: $updater.showSheet) { UpdateSheetView() }
        .alert(developerShortcut.notice ?? "", isPresented: Binding(
            get: { developerShortcut.notice != nil },
            set: { if !$0 { developerShortcut.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
        .onAppear {
            // Hidden developer mode toggle: ⌃⌥⌘D.
            developerShortcut.install()
            if coach.shouldAutoShowSetup { coach.isShowingSetup = true }
            #if DEBUG
            DevLaunchHooks.run(coach: coach, showKoreanCheck: { openWindow(id: KoreanEvalView.windowID) })
            #endif
        }
        .task { await updater.checkAtLaunch() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            List(selection: $selection) {
                ForEach(AppSection.allCases) { section in
                    NavigationLink(value: section) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(section.title).font(.body.weight(.medium))
                                Text(section.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: section.icon)
                                .foregroundStyle(Theme.accent)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            providerFooter
        }
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
    }

    private var brandHeader: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.brandGradient)
                .frame(width: 40, height: 40)
                .overlay(
                    Text("한")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                )
            VStack(alignment: .leading, spacing: 0) {
                Text("Lang Coach").font(.headline)
                Text("Korean").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private var providerFooter: some View {
        Button {
            if coach.isReady { openSettings() } else { coach.isShowingSetup = true }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(coach.isReady ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(coach.providerKind.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(coach.isReady
                         ? (coach.providerKind == .apple ? "Free · runs on this Mac" : coach.model)
                         : "Not set up — click to choose AI")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "gearshape")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .library: LibraryView()
        case .flashcards: FlashcardsView()
        case .conversation: ConversationView()
        case .translate: TranslateView()
        case nil:
            CalloutView(
                systemImage: "sidebar.left",
                title: "Welcome to Lang Coach",
                message: "Pick a section from the sidebar to get started."
            )
        }
    }
}

#else

/// iPhone: a tab per section plus an in-app Settings tab, in place of the Mac's
/// sidebar and Settings window. Settings (provider, model, key) are per device —
/// stored in this iPhone's UserDefaults and Keychain — so a phone can use the
/// on-device model while a Mac uses a cloud provider.
struct ContentView: View {
    @Environment(Coach.self) private var coach
    @State private var tab: PhoneTab = .section(.library)
    @State private var settingsPath: [SettingsRoute] = []
    @AppStorage(DeveloperMode.key) private var developerMode = false
    @State private var unlock = DeveloperModeUnlock()
    @State private var developerModeNotice: String?

    enum PhoneTab: Hashable {
        case section(AppSection)
        case settings
    }

    var body: some View {
        @Bindable var coach = coach
        TabView(selection: $tab) {
            ForEach(AppSection.allCases) { section in
                Tab(section.title, systemImage: section.icon, value: PhoneTab.section(section)) {
                    sectionView(section)
                }
            }
            Tab("Settings", systemImage: "gearshape", value: PhoneTab.settings) {
                NavigationStack(path: $settingsPath) {
                    SettingsView()
                        .navigationDestination(for: SettingsRoute.self) { route in
                            switch route {
                            case .koreanCheck: KoreanEvalView()
                            case .about: AboutSettingsView()
                            }
                        }
                }
            }
            // Nudge toward Settings until an AI provider works on this iPhone.
            .badge(coach.isReady ? 0 : 1)
        }
        .tint(Theme.accent)
        // Hidden developer mode: Library ⇄ Settings, 4 switches within 2 seconds.
        .onChange(of: tab) { old, new in
            let pair: Set<PhoneTab> = [.section(.library), .settings]
            if unlock.register(qualifying: pair.contains(old) && pair.contains(new)) {
                developerMode.toggle()
                developerModeNotice = DeveloperMode.message(enabled: developerMode)
            }
        }
        .alert(developerModeNotice ?? "", isPresented: Binding(
            get: { developerModeNotice != nil },
            set: { if !$0 { developerModeNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
        .environment(\.openAppSettings, OpenAppSettingsAction { tab = .settings })
        .sheet(isPresented: $coach.isShowingSetup) { AISetupView() }
        .onAppear {
            if coach.shouldAutoShowSetup { coach.isShowingSetup = true }
            #if DEBUG
            DevLaunchHooks.run(coach: coach, showKoreanCheck: {
                tab = .settings
                settingsPath = [.koreanCheck]
            })
            #endif
        }
    }

    /// Library and Flashcards push their own detail screens, so they own their
    /// `NavigationStack`s; the practice screens just need one for their toolbars.
    @ViewBuilder
    private func sectionView(_ section: AppSection) -> some View {
        switch section {
        case .library: LibraryView()
        case .flashcards: FlashcardsView()
        case .conversation: NavigationStack { ConversationView() }
        case .translate: NavigationStack { TranslateView() }
        }
    }
}

/// Screens pushed from the iPhone Settings tab.
enum SettingsRoute: Hashable {
    case koreanCheck
    case about
}
#endif

#Preview {
    ContentView()
        .environment(Coach())
        #if os(macOS)
        .environment(UpdateChecker())
        #endif
        .modelContainer(for: [StudyDocument.self, Deck.self, Flashcard.self], inMemory: true)
}
