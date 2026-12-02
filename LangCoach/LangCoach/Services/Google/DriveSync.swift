import Foundation
import Observation
import SwiftData

/// Keeps a chosen Google Drive folder mirrored into the Library.
///
/// The folder is read straight from the Drive API, so this works identically on
/// iPhone and Mac (no "Google Drive for desktop" mount needed). Sync is
/// one-way and non-destructive: new docs are imported, changed docs are
/// re-imported, and nothing is ever deleted locally because it vanished in Drive.
@MainActor
@Observable
final class DriveSync {
    enum Status: Equatable {
        case notLinked
        case idle
        case syncing(String)
        /// Google rejected the stored sign-in; the user has to reconnect.
        case needsSignIn
        case failed(String)
    }

    private(set) var status: Status = .notLinked
    private(set) var folderID: String?
    private(set) var folderName: String?
    private(set) var lastSync: Date?
    /// What the last sync did ("2 new, 1 updated").
    private(set) var lastSummary: String?
    private(set) var lastFailures: [String] = []

    private let container: ModelContainer
    private let processor: NoteProcessor
    private let auth: GoogleAuth

    private enum Keys {
        static let folderID = "drive.folderID"
        static let folderName = "drive.folderName"
        static let lastSync = "drive.lastSync"
    }

    /// How stale the mirror may get before an automatic re-sync.
    private static let autoSyncInterval: TimeInterval = 15 * 60
    private static let maxDepth = 6

    init(container: ModelContainer, processor: NoteProcessor, auth: GoogleAuth) {
        self.container = container
        self.processor = processor
        self.auth = auth
        let defaults = UserDefaults.standard
        folderID = defaults.string(forKey: Keys.folderID)
        folderName = defaults.string(forKey: Keys.folderName)
        lastSync = defaults.object(forKey: Keys.lastSync) as? Date
        status = folderID == nil ? .notLinked : .idle
    }

    private var context: ModelContext { container.mainContext }

    var isLinked: Bool { folderID != nil }
    var isSyncing: Bool { if case .syncing = status { return true } else { return false } }

    // MARK: - Linking

    func link(folder: DriveItem) {
        folderID = folder.id
        folderName = folder.name
        UserDefaults.standard.set(folder.id, forKey: Keys.folderID)
        UserDefaults.standard.set(folder.name, forKey: Keys.folderName)
        status = .idle
        Task { await sync() }
    }

    /// Stop syncing. Already-imported notes are kept.
    func unlink() {
        folderID = nil
        folderName = nil
        lastSync = nil
        lastSummary = nil
        lastFailures = []
        for key in [Keys.folderID, Keys.folderName, Keys.lastSync] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        status = .notLinked
    }

    // MARK: - Sync

    /// Sync if the mirror is stale. Call at launch and when the app returns to
    /// the foreground.
    func syncIfStale() async {
        guard isLinked, !isSyncing else { return }
        if let lastSync, Date().timeIntervalSince(lastSync) < Self.autoSyncInterval { return }
        await sync(userInitiated: false)
    }

    /// - Parameter userInitiated: when false (an automatic background check), a
    ///   transient failure such as being offline is not reported — nobody asked,
    ///   and a warning banner every time the app opens without a connection helps no one.
    func sync(userInitiated: Bool = true) async {
        guard let folderID, !isSyncing else { return }
        status = .syncing("Connecting to Google Drive…")
        let token: String
        do {
            token = try await auth.accessToken()
        } catch GoogleAuthError.refreshRejected, GoogleAuthError.notSignedIn {
            status = .needsSignIn
            return
        } catch {
            status = userInitiated
                ? .failed("Couldn't reach Google. Your notes are unchanged; sync will retry later.")
                : .idle
            return
        }

        let client = DriveClient(token: token)
        var added = 0, updated = 0
        var failures: [String] = []
        var touched: [StudyDocument] = []
        do {
            // Existing Drive-sourced notes and mirrored folders, by source id.
            var docsByPath: [String: StudyDocument] = [:]
            for doc in (try? context.fetch(FetchDescriptor<StudyDocument>())) ?? [] where doc.isFromGoogleDrive {
                docsByPath[doc.sourcePath] = doc
            }
            var foldersByPath: [String: NoteFolder] = [:]
            for folder in (try? context.fetch(FetchDescriptor<NoteFolder>())) ?? []
            where folder.sourcePath.hasPrefix(DriveSource.pathPrefix) {
                foldersByPath[folder.sourcePath] = folder
            }

            // Breadth-first walk of the linked folder; subfolders become NoteFolders.
            var pending: [(id: String, parent: NoteFolder?, depth: Int)] = [(folderID, nil, 0)]
            while !pending.isEmpty {
                let current = pending.removeFirst()
                let items = try await client.children(ofFolder: current.id)
                for item in items {
                    if item.isFolder {
                        guard current.depth < Self.maxDepth else { continue }
                        let path = DriveSource.path(for: item.id)
                        let mirrored: NoteFolder
                        if let existing = foldersByPath[path] {
                            mirrored = existing
                        } else {
                            mirrored = NoteFolder(name: item.name, sourcePath: path, parent: current.parent)
                            context.insert(mirrored)
                            foldersByPath[path] = mirrored
                        }
                        pending.append((item.id, mirrored, current.depth + 1))
                        continue
                    }
                    guard item.isImportable else { continue }
                    let path = DriveSource.path(for: item.id)
                    let existing = docsByPath[path]
                    // Record the Drive creation date even on notes whose content is
                    // unchanged (they were imported before it was tracked).
                    if let existing, let created = item.createdTime, existing.sourceCreated != created {
                        existing.sourceCreated = created
                    }
                    if let existing, let modified = item.modifiedTime, let stored = existing.sourceModified,
                       modified <= stored { continue }
                    status = .syncing("Importing “\(item.name)”…")
                    do {
                        let content = try await fetch(item, client: client)
                        if let existing {
                            existing.title = content.title
                            existing.text = content.text
                            existing.formattedData = content.formatted
                            existing.sourceModified = item.modifiedTime ?? .now
                            touched.append(existing)
                            updated += 1
                        } else {
                            let doc = StudyDocument(
                                title: content.title, sourceFilename: item.name, text: content.text,
                                formattedData: content.formatted, sourcePath: path,
                                sourceModified: item.modifiedTime ?? .now, sourceCreated: item.createdTime,
                                folder: current.parent)
                            context.insert(doc)
                            docsByPath[path] = doc
                            touched.append(doc)
                            added += 1
                        }
                    } catch {
                        failures.append("\(item.name): \(error.localizedDescription)")
                    }
                }
            }
            removeSyncDuplicates()
            try? context.save()
            processor.distill(touched, force: true)

            lastSync = .now
            UserDefaults.standard.set(lastSync, forKey: Keys.lastSync)
            lastFailures = failures
            lastSummary = SyncSummary.describe(added: added, updated: updated, failed: failures.count)
            status = .idle
        } catch let error as DriveError {
            try? context.save()
            if case .http(401, _) = error {
                status = .needsSignIn
            } else {
                status = .failed(error.localizedDescription)
            }
        } catch {
            try? context.save()
            status = userInitiated || !(error is URLError)
                ? .failed("Sync was interrupted (\(error.localizedDescription)). It will pick up where it left off.")
                : .idle
        }
    }

    private func fetch(_ item: DriveItem, client: DriveClient) async throws -> (title: String, text: String, formatted: Data?) {
        if item.isGoogleDoc {
            let html = try await client.exportHTML(fileID: item.id)
            return try DocumentImporter.parseGoogleHTML(html, title: item.name)
        }
        guard let ext = item.importableExtension else { throw DriveError.unreadable(item.name) }
        let data = try await client.download(fileID: item.id)
        let title = (item.name as NSString).deletingPathExtension
        return try DocumentImporter.load(data: data, fileExtension: ext, title: title.isEmpty ? item.name : title)
    }

    /// Two devices syncing the same Drive folder before iCloud has delivered
    /// each other's imports would each create the note. Collapse such twins to
    /// the oldest copy — every device picks the same survivor, so this converges.
    private func removeSyncDuplicates() {
        let all = ((try? context.fetch(FetchDescriptor<StudyDocument>())) ?? []).filter(\.isFromGoogleDrive)
        for (_, group) in Dictionary(grouping: all, by: \.sourcePath) where group.count > 1 {
            let ordered = group.sorted { $0.importedAt < $1.importedAt }
            for duplicate in ordered.dropFirst() { context.delete(duplicate) }
        }
    }
}
