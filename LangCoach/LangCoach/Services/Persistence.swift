import CloudKit
import CoreData
import Foundation
import Observation
import SwiftData

/// Builds the app's one `ModelContainer` and reports how it is being stored.
///
/// **Sync model.** When the build carries the iCloud entitlement, the store is
/// mirrored to the user's private CloudKit database (`cloudKitDatabase:
/// .automatic` picks the container from the entitlements), so notes, cards,
/// review progress, chats and the offline sentence bank follow the user across
/// Mac and iPhone with no account of ours and no server. Unsigned developer
/// builds have no entitlement and transparently stay local-only.
enum Persistence {
    /// UserDefaults key for the user's "Sync with iCloud" switch (default on).
    static let iCloudEnabledKey = "sync.iCloudEnabled"

    enum Mode: Equatable {
        case iCloud
        /// Local store; `reason` explains why it isn't syncing.
        case localOnly(reason: String)
        /// Last-resort store when the on-disk one can't be opened at all.
        case inMemory(reason: String)
    }

    static let modelTypes: [any PersistentModel.Type] = [
        StudyDocument.self, NoteFolder.self, Deck.self, Flashcard.self,
        PracticeSentence.self, ChatSession.self, WordEntry.self, StudyDay.self,
        HanjaCharacter.self,
    ]

    static var schema: Schema { Schema(modelTypes) }

    static var iCloudEnabledByUser: Bool {
        UserDefaults.standard.object(forKey: iCloudEnabledKey) as? Bool ?? true
    }

    static func makeContainer() -> (container: ModelContainer, mode: Mode) {
        #if DEBUG
        initializeCloudKitSchemaIfRequested()
        #endif
        let schema = schema
        let wantsCloud = iCloudEnabledByUser && hasCloudEntitlement
        if wantsCloud {
            do {
                let config = if let url = storeURL {
                    ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .automatic)
                } else {
                    ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
                }
                return (try ModelContainer(for: schema, configurations: [config]), .iCloud)
            } catch {
                // Fall through to a local store rather than refusing to launch.
                return localContainer(schema, reason: "iCloud sync couldn't start: \(error.localizedDescription)")
            }
        }
        let reason = !hasCloudEntitlement
            ? "This build isn't signed for iCloud."
            : "iCloud sync is turned off in Settings."
        return localContainer(schema, reason: reason)
    }

    /// Where this build keeps its store, or `nil` for SwiftData's default
    /// (`Application Support/default.store`, inside the app's container).
    ///
    /// - **Unsandboxed (unsigned) Mac builds** get a file of their own. Outside the
    ///   sandbox the default resolves to `~/Library/Application Support/default.store`,
    ///   which any other unsandboxed SwiftData process also defaults to. Apple's
    ///   `icloudmailagent` is one: it opened a Lang Coach library there and
    ///   lightweight-migrated it to its own schema, dropping every table.
    /// - **Signed Mac builds that sync with CloudKit's Development environment**
    ///   (run from Xcode / `make`) use `Development.store`. They share the app
    ///   container with the installed app, which syncs with Production; one file
    ///   used by both would hold records already marked as uploaded to the other
    ///   environment, so they would never reach it.
    /// - Everything else (installed Mac app, iOS) keeps the default path, so
    ///   existing installs find their library where it already is.
    static var storeURL: URL? {
        #if os(macOS)
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil {
            let base = URL.applicationSupportDirectory
                .appending(path: Bundle.main.bundleIdentifier ?? "com.byisaacs.LangCoach", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            return base.appending(path: "LangCoach.store")
        }
        if usesDevelopmentCloudKit {
            return URL.applicationSupportDirectory.appending(path: "Development.store")
        }
        #endif
        return nil
    }

    #if DEBUG
    /// `make cloudkit-schema` (launch argument `-InitializeCloudKitSchema YES`):
    /// create every record type in the CloudKit **Development** environment, so
    /// the whole schema can be deployed to Production at once. Without this,
    /// CloudKit only learns a type when a record of it is first uploaded, and a
    /// type missing from Production can never sync from TestFlight or the
    /// installed app. Uses a throwaway store; the library is untouched.
    private static func initializeCloudKitSchemaIfRequested() {
        guard UserDefaults.standard.bool(forKey: "InitializeCloudKitSchema") else { return }
        guard usesDevelopmentCloudKit else {
            NSLog("CloudKitSchema: skipped — needs a development-signed build with the iCloud entitlement")
            return
        }
        do {
            let url = URL.temporaryDirectory.appending(path: "cloudkit-schema-\(UUID().uuidString).store")
            let description = NSPersistentStoreDescription(url: url)
            description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
                containerIdentifier: "iCloud.com.byisaacs.LangCoach")
            description.shouldAddStoreAsynchronously = false
            guard let model = NSManagedObjectModel.makeManagedObjectModel(for: modelTypes) else {
                NSLog("CloudKitSchema: FAILED — couldn't build the managed object model")
                return
            }
            let container = NSPersistentCloudKitContainer(name: "CloudKitSchema", managedObjectModel: model)
            container.persistentStoreDescriptions = [description]
            var loadError: Error?
            container.loadPersistentStores { _, error in loadError = error }
            if let loadError { throw loadError }
            try container.initializeCloudKitSchema()
            for store in container.persistentStoreCoordinator.persistentStores {
                try container.persistentStoreCoordinator.remove(store)
            }
            try? FileManager.default.removeItem(at: url)
            NSLog("CloudKitSchema: OK — all record types created in Development")
        } catch {
            NSLog("CloudKitSchema: FAILED — %@", String(describing: error))
        }
    }
    #endif

    /// Whether this build syncs with CloudKit's Development environment. Exported
    /// builds (Developer ID, TestFlight) carry an explicit `Production`
    /// environment entitlement; development-signed builds carry none, which
    /// means Development. iOS can't read its own entitlements, so this is
    /// macOS-only (iOS builds that reach users are always Production).
    static var usesDevelopmentCloudKit: Bool {
        #if os(macOS)
        guard hasCloudEntitlement, let task = SecTaskCreateFromSelf(nil) else { return false }
        let env = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-environment" as CFString, nil)
        return (env as? String) != "Production"
        #else
        return false
        #endif
    }

    private static func localContainer(_ schema: Schema, reason: String) -> (ModelContainer, Mode) {
        do {
            let config = if let url = storeURL {
                ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            } else {
                ModelConfiguration(schema: schema, cloudKitDatabase: .none)
            }
            return (try ModelContainer(for: schema, configurations: [config]), .localOnly(reason: reason))
        } catch {
            // The on-disk store is unreadable (e.g. a failed migration). Launching
            // with a temporary store keeps the app usable and the data file intact
            // for recovery, instead of crash-looping.
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            let container = try! ModelContainer(for: schema, configurations: [config])
            return (container, .inMemory(reason: "Your library couldn't be opened (\(error.localizedDescription)). Nothing you do this session will be saved."))
        }
    }

    /// One-time, the first time a library is opened with iCloud on: mark every
    /// existing record as changed so it is queued for upload.
    ///
    /// CloudKit mirroring exports records from the store's change history. A
    /// library created before sync existed may have no such history for its
    /// older records, which would leave them stranded on the device that made
    /// them — the notes would simply never appear on the phone. Nudging each
    /// record once guarantees they are all sent. (On a device whose store is
    /// still empty this does nothing and just records that it ran.)
    @MainActor
    static func queueExistingRecordsForUpload(in container: ModelContainer, mode: Mode) {
        let key = "sync.didQueueExistingRecords" + (usesDevelopmentCloudKit ? ".development" : "")
        guard mode == .iCloud, !UserDefaults.standard.bool(forKey: key) else { return }
        let context = container.mainContext
        let nudge: TimeInterval = 0.001
        for doc in (try? context.fetch(FetchDescriptor<StudyDocument>())) ?? [] {
            doc.importedAt = doc.importedAt.addingTimeInterval(nudge)
        }
        for folder in (try? context.fetch(FetchDescriptor<NoteFolder>())) ?? [] {
            folder.createdAt = folder.createdAt.addingTimeInterval(nudge)
        }
        for deck in (try? context.fetch(FetchDescriptor<Deck>())) ?? [] {
            deck.createdAt = deck.createdAt.addingTimeInterval(nudge)
        }
        for card in (try? context.fetch(FetchDescriptor<Flashcard>())) ?? [] {
            card.createdAt = card.createdAt.addingTimeInterval(nudge)
        }
        do {
            try context.save()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            // Leave the flag unset so the next launch tries again.
        }
    }

    /// Whether this build was signed with the iCloud (CloudKit) capability.
    static var hasCloudEntitlement: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return (value as? [String])?.contains("CloudKit") ?? false
        #else
        // iOS apps can't inspect their own entitlements. Device and TestFlight
        // builds are always signed with the project's capabilities; without the
        // entitlement `.automatic` simply resolves to a local store.
        return true
        #endif
    }
}

/// Live status of iCloud sync, for display. SwiftData's CloudKit mirroring is
/// `NSPersistentCloudKitContainer` underneath, which announces every setup /
/// import / export pass through a notification — this turns those into a
/// "Synced 2 minutes ago" / "Syncing…" / error line.
@MainActor
@Observable
final class SyncMonitor {
    enum Phase: Equatable {
        case off(String)
        case waiting
        case syncing
        case synced
        case failed(String)
    }

    private(set) var phase: Phase
    private(set) var lastSynced: Date?
    let mode: Persistence.Mode

    private var inFlight: Set<UUID> = []
    private var showSyncing: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    init(mode: Persistence.Mode) {
        self.mode = mode
        switch mode {
        case .iCloud:
            phase = .waiting
        case .localOnly(let reason), .inMemory(let reason):
            phase = .off(reason)
        }
        guard mode == .iCloud else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event else { return }
            let id = event.identifier
            let finished = event.endDate != nil
            let succeeded = event.succeeded
            let message = event.error.map(Self.describe)
            MainActor.assumeIsolated {
                self?.handle(id: id, finished: finished, succeeded: succeeded, error: message)
            }
        }
    }

    private func handle(id: UUID, finished: Bool, succeeded: Bool, error: String?) {
        guard finished else {
            inFlight.insert(id)
            // Every local save starts an export that usually finishes in under a
            // second (and a background job like distilling saves once per note).
            // Only say "Syncing…" for work that is still running after a moment,
            // so the status line doesn't flicker on every save.
            if phase != .syncing, showSyncing == nil {
                showSyncing = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled else { return }
                    self.showSyncing = nil
                    if !self.inFlight.isEmpty { self.phase = .syncing }
                }
            }
            return
        }
        inFlight.remove(id)
        if inFlight.isEmpty {
            showSyncing?.cancel()
            showSyncing = nil
        }
        if succeeded {
            lastSynced = .now
            if inFlight.isEmpty { phase = .synced }
        } else if let error {
            phase = .failed(error)
        }
    }

    var isSyncing: Bool { mode == .iCloud }

    /// One line for status rows.
    var summary: String {
        switch phase {
        case .off(let reason): return reason
        case .waiting: return "Waiting for iCloud…"
        case .syncing: return "Syncing with iCloud…"
        case .synced:
            guard let lastSynced else { return "Up to date" }
            return "Synced \(lastSynced.formatted(.relative(presentation: .named)))"
        case .failed(let message): return message
        }
    }

    var symbol: String {
        switch phase {
        case .off: return "icloud.slash"
        case .waiting, .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .synced: return "checkmark.icloud"
        case .failed: return "exclamationmark.icloud"
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if let ck = error as? CKError {
            switch ck.code {
            case .notAuthenticated:
                return "Sign in to iCloud in system Settings to sync between devices."
            case .quotaExceeded:
                return "Your iCloud storage is full, so changes can't sync."
            case .networkUnavailable, .networkFailure:
                return "Offline — changes will sync when you're back online."
            default:
                break
            }
        }
        return "iCloud sync problem: \(error.localizedDescription)"
    }
}
