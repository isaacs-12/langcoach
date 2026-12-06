import SwiftData
import SwiftUI

/// Every long-lived service, created once at launch. Injected into each scene
/// through `View.appServices(_:)` so no scene can be missed — `Settings` and
/// the auxiliary windows are separate scene trees, and a missing
/// `@Environment` object there is a crash, not a compile error.
@MainActor
struct AppServices {
    let container: ModelContainer
    let syncMonitor: SyncMonitor
    let connectivity: Connectivity
    let coach: Coach
    let processor: NoteProcessor
    let googleAuth: GoogleAuth
    let driveSync: DriveSync
    let navigator = AppNavigator()
    #if os(macOS)
    let folderManager: NotesFolderManager
    let updater = UpdateChecker()
    #endif

    init() {
        let (container, mode) = Persistence.makeContainer()
        self.container = container
        syncMonitor = SyncMonitor(mode: mode)
        connectivity = Connectivity()
        coach = Coach(connectivity: connectivity, hosted: HostedAccount())
        processor = NoteProcessor(container: container, coach: coach)
        googleAuth = GoogleAuth()
        driveSync = DriveSync(container: container, processor: processor, auth: googleAuth)
        #if os(macOS)
        folderManager = NotesFolderManager(container: container, processor: processor, googleAuth: googleAuth)
        #endif
    }

    /// Kick off everything that should happen at launch. Safe to call again.
    func start() {
        Persistence.queueExistingRecordsForUpload(in: container, mode: syncMonitor.mode)
        googleAuth.start()
        #if os(macOS)
        folderManager.start()
        #endif
        refresh()
    }

    /// Catch up on background work: called at launch, when the app returns to
    /// the foreground, and when the network comes back.
    func refresh() {
        processor.distillPending()
        processor.annotateHanjaPending()
        Task { await driveSync.syncIfStale() }
    }
}

extension View {
    func appServices(_ services: AppServices) -> some View {
        let view = self
            .environment(services.coach)
            .environment(services.connectivity)
            .environment(services.syncMonitor)
            .environment(services.processor)
            .environment(services.googleAuth)
            .environment(services.driveSync)
            .environment(services.navigator)
            .modelContainer(services.container)
        #if os(macOS)
        return view
            .environment(services.folderManager)
            .environment(services.updater)
        #else
        return view
        #endif
    }
}

@main
@MainActor
struct LangCoachApp: App {
    @State private var services = AppServices()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .appServices(services)
                .task { services.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { services.refresh() }
                }
                .onChange(of: services.connectivity.reconnectCount) { _, _ in
                    services.refresh()
                }
                // Adding an API key (or switching provider) is what makes cloud
                // AI available; notes that synced in before that need distilling.
                .onChange(of: services.coach.canUseCloudAI) { _, ready in
                    if ready { services.processor.distillPending() }
                }
        }
        #if os(macOS)
        .windowToolbarStyle(.unified)
        // Open large and only slightly wide — closer to square than the old default.
        .defaultSize(width: 1240, height: 940)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Lang Coach") { AboutPanel.show() }
                Button("Check for Updates…") { services.updater.userRequestedCheck() }
            }
        }
        #endif

        #if os(macOS)
        // A standalone reader window for a single note, opened from the Library
        // with `openWindow(id: "note-reader", value: <persistentModelID>)`. Keyed
        // on the note's identifier so re-opening the same note reuses its window.
        WindowGroup(id: "note-reader", for: PersistentIdentifier.self) { $documentID in
            if let documentID {
                NoteReaderView(documentID: documentID)
                    .appServices(services)
            }
        }
        .windowToolbarStyle(.unified)
        // Portrait, page-like proportions rather than a wide slab.
        .defaultSize(width: 700, height: 880)

        // A focused review window for one lesson, opened from the Library with
        // `openWindow(id: "lesson-review", value: <persistentModelID>)`.
        WindowGroup(id: "lesson-review", for: PersistentIdentifier.self) { $documentID in
            if let documentID {
                TargetedReviewWindow(documentID: documentID)
                    .appServices(services)
            }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 860, height: 760)

        // "Korean check": compare providers on the app's real Korean tasks.
        // Opened from Settings → Tools in developer mode.
        Window("Korean check", id: KoreanEvalView.windowID) {
            KoreanEvalView()
                .appServices(services)
        }
        .defaultSize(width: 860, height: 760)

        Settings {
            SettingsView()
                .appServices(services)
        }
        #endif
    }
}

#if os(macOS)
/// The standard macOS About panel, with a small credits blurb. Version and
/// copyright come from the bundle (MARKETING_VERSION /
/// NSHumanReadableCopyright build settings).
@MainActor
enum AboutPanel {
    static func show() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSMutableAttributedString(
            string: "A local-first Korean study companion built around your own class notes.\nMade by Isaac Smith\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        )
        credits.append(NSAttributedString(
            string: "github.com/\(AppInfo.repo)",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .link: AppInfo.repoURL,
                .paragraphStyle: paragraph,
            ]
        ))
        NSApp.activate(ignoringOtherApps: true)
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
#endif
