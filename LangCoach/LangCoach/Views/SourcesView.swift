import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Drive folder sync reads the whole Drive (`drive.readonly`, a restricted scope
/// Google hasn't verified for this app), so it's offered only to people already
/// using it, or in developer mode. Everyone else adds Drive notes with Import
/// Files, through the Google Drive app or Google Drive for desktop.
enum DriveOffer {
    @MainActor
    static func isOffered(auth: GoogleAuth, sync: DriveSync) -> Bool {
        UserDefaults.standard.bool(forKey: DeveloperMode.key)
            || auth.isSignedIn || auth.needsReconnect || sync.isLinked
    }

    static var importHint: String {
        #if os(macOS)
        "To add notes from Google Drive, use Import Files and open them from your Google Drive folder (Google Drive for desktop), or link that folder below to keep it in sync."
        #else
        "To add notes from Google Drive, use Import Files in the Library and pick them from Google Drive in the Files browser (it appears once the Google Drive app is installed)."
        #endif
    }
}

/// Human-readable Google Drive sync status, shared by every place that shows it.
@MainActor
enum DriveStatusText {
    static func line(for sync: DriveSync) -> String {
        switch sync.status {
        case .notLinked:
            return "Google Drive isn't connected"
        case .needsSignIn:
            return "Google Drive needs you to sign in again"
        case .syncing(let detail):
            return detail
        case .failed(let message):
            return message
        case .idle:
            let name = sync.folderName ?? "Google Drive"
            guard let last = sync.lastSync else { return "“\(name)” — not synced yet" }
            return "“\(name)” synced \(last.formatted(.relative(presentation: .named)))"
        }
    }
}

/// A slim strip above the note list that appears only when there is something
/// worth knowing: a sync in progress, notes being processed, or a problem that
/// needs the user (the classic "why aren't my new notes showing up?").
struct SyncStatusStrip: View {
    @Environment(DriveSync.self) private var driveSync
    @Environment(NoteProcessor.self) private var processor
    @Environment(AppNavigator.self) private var navigator
    #if os(macOS)
    @Environment(NotesFolderManager.self) private var folderManager
    #endif

    private var localSyncing: Bool {
        #if os(macOS)
        return folderManager.isSyncing
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            switch driveSync.status {
            case .needsSignIn:
                row("exclamationmark.triangle.fill", Theme.warning,
                    "Google Drive is disconnected. New notes won't sync until you sign in again.",
                    action: "Reconnect")
            case .failed(let message):
                row("exclamationmark.triangle.fill", Theme.warning, message, action: "Details")
            case .syncing(let detail):
                progressRow(detail)
            case .idle, .notLinked:
                if localSyncing { progressRow("Checking your notes folder…") }
            }
            if !processor.distilling.isEmpty {
                let count = processor.distilling.count
                progressRow("Preparing study material for \(count) note\(count == 1 ? "" : "s")…")
            }
        }
    }

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func row(_ icon: String, _ tint: Color, _ text: String, action: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action) { navigator.showingSources = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.14))
    }
}

/// One place that answers "where do my notes come from, and are they up to
/// date?" — iCloud (device-to-device), Google Drive, and (on the Mac) a linked
/// folder — each with its status, last sync, and a Sync Now button.
struct SourcesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(GoogleAuth.self) private var googleAuth
    @Environment(DriveSync.self) private var driveSync
    #if os(macOS)
    @Environment(NotesFolderManager.self) private var folderManager
    @State private var pickingLocalFolder = false
    #endif

    @AppStorage(DeveloperMode.key) private var developerMode = false
    @State private var choosingDriveFolder = false
    @State private var errorText: String?
    @State private var signingIn = false

    var body: some View {
        NavigationStack {
            Form {
                iCloudSection
                if DriveOffer.isOffered(auth: googleAuth, sync: driveSync) || developerMode {
                    driveSection
                } else {
                    driveImportHint
                }
                #if os(macOS)
                localFolderSection
                #endif
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.danger)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Sync & sources")
            .inlineNavigationTitle()
            .sheetCloseButton()
            .sheet(isPresented: $choosingDriveFolder) {
                DriveFolderPicker { folder in
                    driveSync.link(folder: folder)
                }
            }
            #if os(macOS)
            .fileImporter(isPresented: $pickingLocalFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): folderManager.chooseFolder(url)
                case .failure(let error): errorText = error.localizedDescription
                }
            }
            #endif
        }
        .sheetFrame(width: 540, height: 620)
    }

    // MARK: - iCloud

    private var iCloudSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: syncMonitor.symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud").font(.body.weight(.medium))
                    Text(syncMonitor.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Between your devices")
        } footer: {
            Text("Notes, flashcards, review progress, chats and saved sentences sync automatically between your Mac and iPhone through your private iCloud. Nothing to set up beyond being signed in to iCloud on both.")
        }
    }

    // MARK: - Google Drive

    private var driveImportHint: some View {
        Section {
            Text(DriveOffer.importHint)
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("Google Drive")
        }
    }

    @ViewBuilder
    private var driveSection: some View {
        Section {
            if !googleAuth.isConfigured {
                Text("Google sign-in isn't configured in this build.")
                    .foregroundStyle(.secondary)
            } else if !googleAuth.isSignedIn {
                if googleAuth.needsReconnect {
                    Label("Google signed you out. Sign in again to keep your Drive notes syncing.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                        .font(.callout)
                }
                Button {
                    signIn()
                } label: {
                    if signingIn {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(googleAuth.needsReconnect ? "Reconnect Google Drive" : "Connect Google Drive",
                              systemImage: "person.crop.circle.badge.plus")
                    }
                }
                .disabled(signingIn)
            } else {
                LabeledContent("Account", value: googleAuth.email ?? "Signed in")
                if driveSync.isLinked {
                    LabeledContent("Folder", value: driveSync.folderName ?? "—")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            if driveSync.isSyncing { ProgressView().controlSize(.small) }
                            Text(DriveStatusText.line(for: driveSync))
                                .font(.callout)
                                .foregroundStyle(statusIsProblem ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.primary))
                        }
                        if let summary = driveSync.lastSummary, !driveSync.isSyncing {
                            Text("Last sync: \(summary)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !driveSync.lastFailures.isEmpty {
                        DisclosureGroup("\(driveSync.lastFailures.count) file(s) couldn't be imported") {
                            ForEach(driveSync.lastFailures, id: \.self) { failure in
                                Text(failure).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        Task { await driveSync.sync() }
                    } label: {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(driveSync.isSyncing)
                    Button {
                        choosingDriveFolder = true
                    } label: {
                        Label("Choose a Different Folder…", systemImage: "folder")
                    }
                    Button(role: .destructive) {
                        driveSync.unlink()
                    } label: {
                        Label("Stop Syncing This Folder", systemImage: "xmark.circle")
                    }
                } else {
                    Button {
                        choosingDriveFolder = true
                    } label: {
                        Label("Choose a Drive Folder to Sync…", systemImage: "folder.badge.plus")
                    }
                }
                Button(role: .destructive) {
                    driveSync.unlink()
                    googleAuth.signOut()
                } label: {
                    Label("Sign Out of Google", systemImage: "person.crop.circle.badge.xmark")
                }
            }
        } header: {
            Text("Google Drive")
        } footer: {
            Text("Pick the Drive folder where your class notes live. Lang Coach checks it when you open the app (and when you tap Sync Now), imports new Google Docs, and updates ones that changed. It only ever reads from Drive, and never deletes a note because it disappeared there.")
        }
    }

    private var statusIsProblem: Bool {
        switch driveSync.status {
        case .failed, .needsSignIn: return true
        default: return false
        }
    }

    private func signIn() {
        errorText = nil
        signingIn = true
        Task {
            defer { signingIn = false }
            do {
                try await googleAuth.signIn()
                if driveSync.isLinked {
                    await driveSync.sync()
                } else {
                    choosingDriveFolder = true
                }
            } catch GoogleAuthError.cancelled {
                // user dismissed — no-op
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    // MARK: - Local folder (macOS)

    #if os(macOS)
    private var localFolderSection: some View {
        Section {
            if folderManager.isLinked {
                LabeledContent("Folder", value: folderManager.folderName ?? "—")
                HStack(spacing: 8) {
                    if folderManager.isSyncing { ProgressView().controlSize(.small) }
                    Text(localStatus).font(.callout)
                }
                if !folderManager.lastFailures.isEmpty {
                    DisclosureGroup("\(folderManager.lastFailures.count) file(s) couldn't be imported") {
                        ForEach(folderManager.lastFailures, id: \.self) { failure in
                            Text(failure).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    Task { await folderManager.sync() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(folderManager.isSyncing)
                Button(role: .destructive) {
                    folderManager.unlink()
                } label: {
                    Label("Unlink Folder", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    pickingLocalFolder = true
                } label: {
                    Label("Link a Folder on This Mac…", systemImage: "folder.badge.plus")
                }
            }
        } header: {
            Text("Folder on this Mac")
        } footer: {
            Text("Notes in a linked folder are imported and kept up to date live while the app is open. Use this for files that aren't in Google Drive. If the same Google Doc is reachable both ways, the Google Drive connection above takes precedence.")
        }
    }

    private var localStatus: String {
        if folderManager.isSyncing { return "Checking for changes…" }
        guard let last = folderManager.lastSyncDate else { return "Not synced yet" }
        let when = last.formatted(.relative(presentation: .named))
        if let summary = folderManager.lastSummary { return "Synced \(when) — \(summary.lowercased())" }
        return "Synced \(when)"
    }
    #endif
}

// MARK: - Drive folder picker

/// Browses Google Drive folders (My Drive and Shared with me) to choose the
/// one to keep in sync.
struct DriveFolderPicker: View {
    var onChoose: (DriveItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(GoogleAuth.self) private var googleAuth

    @State private var root: DriveClient.Root = .myDrive
    /// Folders descended into, outermost first.
    @State private var path: [DriveItem] = []
    @State private var items: [DriveItem] = []
    @State private var loading = false
    @State private var errorText: String?

    private var folders: [DriveItem] { items.filter(\.isFolder) }
    private var importableCount: Int { items.filter { !$0.isFolder && $0.isImportable }.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Location", selection: $root) {
                    ForEach(DriveClient.Root.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding()
                breadcrumb
                Divider()
                listing
                Divider()
                footer
            }
            .navigationTitle("Choose a folder")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .sheetFrame(width: 500, height: 560)
        .task(id: locationKey) { await load() }
    }

    private var locationKey: String { root.rawValue + "/" + path.map(\.id).joined(separator: "/") }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            if !path.isEmpty {
                Button {
                    path.removeLast()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
            }
            Text(([root.title] + path.map(\.name)).joined(separator: " › "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var listing: some View {
        if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorText {
            CalloutView(systemImage: "exclamationmark.triangle", title: "Couldn't load Drive",
                        message: errorText, actionTitle: "Try again", action: { Task { await load() } })
        } else if folders.isEmpty {
            CalloutView(systemImage: "folder",
                        title: "No subfolders here",
                        message: path.isEmpty
                            ? "Open a folder to sync it."
                            : "\(importableCount) note\(importableCount == 1 ? "" : "s") in this folder can be imported.")
        } else {
            List(folders) { folder in
                Button {
                    path.append(folder)
                } label: {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.accent)
                        Text(folder.name).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }

    private var footer: some View {
        HStack {
            if let current = path.last {
                VStack(alignment: .leading, spacing: 1) {
                    Text(current.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(importableCount) importable note\(importableCount == 1 ? "" : "s") here, plus subfolders")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Open the folder that holds your class notes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Sync This Folder") {
                if let current = path.last {
                    onChoose(current)
                    dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(path.isEmpty || loading)
        }
        .padding()
    }

    private func load() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let client = DriveClient(token: try await googleAuth.accessToken())
            if let current = path.last {
                items = try await client.children(ofFolder: current.id)
            } else {
                items = try await client.children(of: root)
            }
        } catch is CancellationError {
            // Navigated away mid-load.
        } catch let error as URLError where error.code == .cancelled {
            // Same, surfaced by URLSession.
        } catch {
            items = []
            errorText = error.localizedDescription
        }
    }
}
