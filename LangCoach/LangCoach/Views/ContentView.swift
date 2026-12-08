import SwiftData
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case today
    case library
    case flashcards
    case drills
    case conversation
    case translate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "Today"
        case .library: return "Library"
        case .flashcards: return "Flashcards"
        case .drills: return "Drills"
        case .conversation: return "Conversation"
        case .translate: return "Translate"
        }
    }

    /// Short label for the iOS tab bar.
    var tabTitle: String {
        switch self {
        case .flashcards: return "Cards"
        case .conversation: return "Chat"
        default: return title
        }
    }

    var subtitle: String {
        switch self {
        case .today: return "Your daily practice"
        case .library: return "Import & manage notes"
        case .flashcards: return "Study vocab with SRS"
        case .drills: return "Quizzes & numbers, offline"
        case .conversation: return "Practice texting"
        case .translate: return "Test your translation"
        }
    }

    var icon: String {
        switch self {
        case .today: return "sun.max.fill"
        case .library: return "books.vertical.fill"
        case .flashcards: return "rectangle.on.rectangle.angled.fill"
        case .drills: return "bolt.fill"
        case .conversation: return "bubble.left.and.bubble.right.fill"
        case .translate: return "character.book.closed.fill"
        }
    }

    /// The iOS tab bar comfortably fits five; Drills is reached from Today and
    /// Flashcards there.
    static let tabs: [AppSection] = [.today, .library, .flashcards, .conversation, .translate]
}

struct ContentView: View {
    @Environment(Coach.self) private var coach
    @Environment(AppNavigator.self) private var navigator
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(\.modelContext) private var modelContext
    @AppStorage(DeveloperMode.key) private var developerMode = false
    @State private var unlock = DeveloperModeUnlock()
    @State private var developerModeNotice: String?

    var body: some View {
        @Bindable var coach = coach
        VStack(spacing: 0) {
            if case .inMemory(let reason) = syncMonitor.mode {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Theme.danger)
            }
            platformRoot
        }
        // First-run "Choose how Lang Coach thinks" (Cloud, on-device, OpenRouter,
        // Gemini) — and, once per launch, the OK for a provider set up without one.
        .sheet(isPresented: $coach.isShowingSetup) { AISetupView() }
        .onAppear {
            if coach.shouldAutoShowSetup || coach.needsConsent { coach.isShowingSetup = true }
            #if DEBUG
            DevLaunchHooks.run(coach: coach, navigator: navigator, context: modelContext)
            #endif
        }
        // Hidden developer mode: Today ⇄ Library, 4 switches within 2 seconds.
        .onChange(of: navigator.section) { old, new in
            let pair: Set<AppSection> = [.today, .library]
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
    }

    @ViewBuilder
    static func detail(for section: AppSection) -> some View {
        switch section {
        case .today: TodayView()
        case .library: LibraryView()
        case .flashcards: FlashcardsView()
        case .drills: DrillsHubView()
        case .conversation: ConversationView()
        case .translate: TranslateView()
        }
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// A sidebar when there's room (iPad, full screen or a wide split), a tab
    /// bar when there isn't (iPhone, or an iPad window narrowed by Split View
    /// or Slide Over). Switches live as the window is resized.
    private var platformRoot: some View {
        @Bindable var navigator = navigator
        return Group {
            if sizeClass == .regular {
                NavigationSplitView {
                    List(selection: Binding<AppSection?>(
                        get: { navigator.section },
                        set: { if let new = $0 { navigator.section = new } }
                    )) {
                        Section {
                            ForEach(AppSection.allCases) { section in
                                Label(section.title, systemImage: section.icon).tag(section)
                            }
                        }
                        Section {
                            Button {
                                navigator.showingSettings = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                            }
                        } footer: {
                            Label(syncMonitor.summary, systemImage: syncMonitor.symbol)
                                .font(.caption2)
                        }
                    }
                    .navigationTitle("Lang Coach")
                } detail: {
                    NavigationStack {
                        Self.detail(for: navigator.section)
                    }
                    .id(navigator.section)
                }
            } else {
                TabView(selection: $navigator.section) {
                    ForEach(AppSection.tabs) { section in
                        NavigationStack {
                            Self.detail(for: section)
                        }
                        .tabItem { Label(section.tabTitle, systemImage: section.icon) }
                        .tag(section)
                    }
                }
            }
        }
        .tint(Theme.accent)
        .onChange(of: sizeClass) { _, new in
            // Drills has no tab of its own; land somewhere that exists.
            if new != .regular, !AppSection.tabs.contains(navigator.section) {
                navigator.section = .flashcards
            }
        }
        .sheet(isPresented: $navigator.showingSettings) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("Settings")
                    .inlineNavigationTitle()
                    .sheetCloseButton()
            }
        }
        .sheet(isPresented: $navigator.showingKoreanCheck) {
            NavigationStack {
                KoreanEvalView()
                    .sheetCloseButton()
            }
        }
    }
    #else
    @Environment(\.openWindow) private var openWindow
    @Environment(UpdateChecker.self) private var updater
    @Environment(\.openSettings) private var openSettings

    private var platformRoot: some View {
        @Bindable var updater = updater
        @Bindable var navigator = navigator
        return NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack {
                Self.detail(for: navigator.section)
            }
            // A fresh stack per section, so a pushed note doesn't linger when
            // switching sections.
            .id(navigator.section)
        }
        .frame(minWidth: 900, minHeight: 600)
        .bringsWindowForward(on: navigator.revealCount)
        .sheet(isPresented: $updater.showSheet) { UpdateSheetView() }
        .task { await updater.checkAtLaunch() }
        .onChange(of: navigator.showingSettings) { _, show in
            guard show else { return }
            openSettings()
            navigator.showingSettings = false
        }
        .onChange(of: navigator.showingKoreanCheck) { _, show in
            guard show else { return }
            openWindow(id: KoreanEvalView.windowID)
            navigator.showingKoreanCheck = false
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            List(selection: Binding<AppSection?>(
                get: { navigator.section },
                set: { if let new = $0 { navigator.section = new } }
            )) {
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
            syncFooter
            Divider()
            providerFooter
        }
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
    }

    private var brandHeader: some View {
        HStack(spacing: 12) {
            BrandMark(size: 40)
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

    private var syncFooter: some View {
        Button {
            navigator.section = .library
            navigator.showingSources = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: syncMonitor.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(syncMonitor.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sync status — click for details")
    }

    private var providerFooter: some View {
        Button {
            if coach.readiness == .notConfigured { coach.isShowingSetup = true } else { openSettings() }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(coach.canUseAI ? Theme.success : Theme.warning)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(coach.providerKind.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(providerStatus)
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

    private var providerStatus: String {
        switch coach.readiness {
        case .ready: return coach.providerKind.usesAPIKey ? coach.model : "Connected"
        case .onDevice: return "On-device model"
        case .offline: return "Offline"
        case .notConfigured: return "Not set up — click to configure"
        }
    }
    #endif
}
