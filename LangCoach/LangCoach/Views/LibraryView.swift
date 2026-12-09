import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @Environment(AppNavigator.self) private var navigator
    @Environment(NoteProcessor.self) private var processor
    @Environment(GoogleAuth.self) private var googleAuth
    @Environment(DriveSync.self) private var driveSync
    #if os(macOS)
    @Environment(NotesFolderManager.self) private var folderManager
    #endif

    @Query(sort: \StudyDocument.importedAt, order: .reverse) private var documents: [StudyDocument]
    @Query private var folders: [NoteFolder]

    @State private var selection: Set<StudyDocument> = []
    /// How notes are ordered in every list (top level and inside folders).
    @AppStorage("libraryNoteSort") private var noteSort: NoteSortOrder = .dateDesc
    /// Every note on one dated timeline (default), or the folder tree.
    @AppStorage("libraryLayout") private var layout: LibraryLayout = .timeline
    @AppStorage(DeveloperMode.key) private var developerMode = false
    @State private var importing = false
    @State private var pasting = false
    @State private var importError: String?
    /// Picked files that look like notes already in the Library, awaiting the
    /// user's call: skip them or import a second copy.
    @State private var duplicates: [NoteProcessor.LoadedNote] = []
    /// Expanded folder IDs (session-only disclosure state).
    @State private var expandedFolders: Set<PersistentIdentifier> = []
    @State private var drag = DragContext()
    @State private var renamingFolder: NoteFolder?
    @State private var renameText = ""
    @State private var pendingDeleteFolder: NoteFolder?
    @State private var rootDropTargeted = false
    @State private var search = ""
    /// A note opened from elsewhere (e.g. a deck's lesson link) on a narrow screen.
    @State private var pushedNote: StudyDocument?

    /// Top-level folders, sorted by name.
    private var rootFolders: [NoteFolder] {
        folders
            .filter { $0.parent == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Notes not filed under any folder, ordered by the chosen sort.
    private var rootDocuments: [StudyDocument] {
        noteSort.sorted(documents.filter { $0.folder == nil })
    }

    private var searchResults: [StudyDocument] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return noteSort.sorted(documents.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query)
        })
    }

    var body: some View {
        @Bindable var navigator = navigator
        Group {
            if documents.isEmpty && folders.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { addMenu }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    navigator.showingSources = true
                } label: {
                    Label("Sync & sources", systemImage: sourcesIcon)
                }
                .help("See where your notes come from and when they last synced")
            }
            ToolbarItem(placement: .primaryAction) { viewMenu }
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: DocumentImporter.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .failure(let error): importError = error.localizedDescription
            case .success(let urls): importFiles(urls)
            }
        }
        .sheet(isPresented: $navigator.showingSources) { SourcesView() }
        .sheet(isPresented: $pasting) { PasteNoteSheet() }
        .alert(duplicatesTitle, isPresented: Binding(
            get: { !duplicates.isEmpty },
            set: { if !$0 { duplicates = [] } }
        )) {
            Button("Skip", role: .cancel) { duplicates = [] }
            Button("Import a copy") { importDuplicates() }
            if duplicates.count == 1, let existing = duplicates.first?.duplicateOf {
                Button("Open existing note") {
                    duplicates = []
                    navigator.show(existing)
                }
            }
        } message: {
            Text(duplicatesMessage)
        }
        .alert("Import problem", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .alert("Rename folder", isPresented: Binding(
            get: { renamingFolder != nil },
            set: { if !$0 { renamingFolder = nil } }
        )) {
            TextField("Folder name", text: $renameText)
            Button("Rename") {
                if let folder = renamingFolder {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        folder.name = trimmed
                        try? context.save()
                    }
                }
                renamingFolder = nil
            }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        }
        .confirmationDialog(
            "Delete this folder?",
            isPresented: Binding(
                get: { pendingDeleteFolder != nil },
                set: { if !$0 { pendingDeleteFolder = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteFolder
        ) { folder in
            Button("Delete Folder", role: .destructive) {
                context.delete(folder)
                try? context.save()
                pendingDeleteFolder = nil
            }
            Button("Cancel", role: .cancel) { pendingDeleteFolder = nil }
        } message: { _ in
            Text("Subfolders are removed too. The notes inside are kept and moved to the top level.")
        }
    }

    private var sourcesIcon: String {
        if driveSync.status == .needsSignIn { return "exclamationmark.arrow.triangle.2.circlepath" }
        return "arrow.triangle.2.circlepath"
    }

    // MARK: - Empty state

    private var driveOffered: Bool {
        _ = developerMode  // re-render when developer mode changes
        return DriveOffer.isOffered(auth: googleAuth, sync: driveSync)
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 14) {
                CalloutView(
                    systemImage: "tray.and.arrow.down.fill",
                    title: "Add your class notes",
                    message: "Lang Coach turns your own lessons into flashcards, chats and translation drills. Notes you add on one device appear on your others through iCloud.",
                    actionTitle: driveOffered ? "Connect Google Drive…" : nil,
                    action: driveOffered ? { navigator.showingSources = true } : nil
                )
                .frame(minHeight: 330)
                Button { importing = true } label: {
                    Label("Import files…", systemImage: "doc.badge.plus").frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                Button { pasting = true } label: {
                    Label("Paste text…", systemImage: "doc.on.clipboard").frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                SyncStatusStrip()
                    .frame(maxWidth: 420)
                    .padding(.top, 8)
            }
            .padding(.bottom, 30)
        }
    }

    // MARK: - Layout

    /// Notes beside the open note when there's room; a list that pushes
    /// into the note when there isn't.
    private var content: some View {
        WidthReader { wide in
            if wide {
                ColumnSplit {
                    VStack(spacing: 0) {
                        SyncStatusStrip()
                        refreshableList(wide: true)
                    }
                } detail: {
                    docDetail
                }
                .onAppear { revealRequestedNote(wide: true) }
                .onChange(of: navigator.revealNote) { revealRequestedNote(wide: true) }
            } else {
                VStack(spacing: 0) {
                    SyncStatusStrip()
                    refreshableList(wide: false)
                }
                .navigationDestination(item: $pushedNote) { NoteDetailView(doc: $0) }
                .onAppear { revealRequestedNote(wide: false) }
                .onChange(of: navigator.revealNote) { revealRequestedNote(wide: false) }
            }
        }
        .navigationDestination(for: StudyDocument.self) { doc in
            NoteDetailView(doc: doc)
        }
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            importFiles(urls)
            return !urls.isEmpty
        }
        #endif
    }

    private func refreshableList(wide: Bool) -> some View {
        docList(wide: wide).refreshable { await driveSync.sync() }
    }

    /// - Parameter wide: whether the list sits beside a detail pane. Only then
    ///   does it track a selection; in a narrow (iPhone) list, a selection
    ///   binding makes rows select instead of opening the note.
    private func docList(wide: Bool) -> some View {
        List(selection: wide ? $selection : nil) {
            if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                if searchResults.isEmpty {
                    Text("No notes match “\(search)”.").foregroundStyle(.secondary)
                }
                ForEach(searchResults) { doc in
                    documentRow(doc, showsFolder: true)
                }
            } else if layout == .timeline {
                ForEach(noteSort.sections(documents)) { section in
                    if let title = section.title {
                        Section(title) {
                            ForEach(section.docs) { documentRow($0, showsFolder: true) }
                        }
                    } else {
                        ForEach(section.docs) { documentRow($0, showsFolder: true) }
                    }
                }
            } else {
                #if os(macOS)
                rootDropZone
                #endif
                ForEach(rootFolders) { folder in
                    FolderRow(
                        folder: folder, roots: rootFolders, selection: $selection,
                        expanded: $expandedFolders, drag: drag, sort: noteSort,
                        onRename: beginRename, onNewSubfolder: { createFolder(parent: $0) },
                        onNewFolder: { createFolder(withSelection: $0) },
                        onDelete: { pendingDeleteFolder = $0 },
                        onOpen: openNote
                    )
                }
                ForEach(rootDocuments) { doc in
                    documentRow(doc)
                }
            }
        }
        .searchable(text: $search, prompt: "Search notes")
    }

    private func documentRow(_ doc: StudyDocument, showsFolder: Bool = false) -> some View {
        DocumentRow(doc: doc, roots: rootFolders, showsFolder: showsFolder, selection: $selection,
                    drag: drag, onNewFolder: { createFolder(withSelection: $0) },
                    onOpen: openNote)
    }

    #if os(macOS)
    /// Top-level drop zone: drag a note or folder here to move it out of any
    /// folder. Doubles as a header anchoring the tree.
    private var rootDropZone: some View {
        HStack(spacing: 6) {
            Image(systemName: "tray.full")
                .foregroundStyle(.secondary)
            Text("All Notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(rootDropTargeted ? Theme.accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onDrop(of: [.text], isTargeted: $rootDropTargeted) { _ in
            guard !drag.items.isEmpty else { return false }
            moveItems(drag.items, to: nil, context: context)
            drag.items = []
            return true
        }
    }

    #endif

    /// The note shown in the detail pane: the single selected note, or the
    /// most recent lesson when nothing is selected. Nil while several are selected.
    private var detailDoc: StudyDocument? {
        if selection.count == 1 { return selection.first }
        if selection.isEmpty { return documents.max { $0.lessonDate < $1.lessonDate } }
        return nil
    }

    @ViewBuilder
    private var docDetail: some View {
        if selection.count > 1 {
            CalloutView(
                systemImage: "checklist",
                title: "\(selection.count) notes selected",
                message: "Drag them into a folder, or right-click to move or delete them together."
            )
        } else if let doc = detailDoc {
            NoteDetailView(doc: doc)
                .id(doc.persistentModelID)
        } else {
            CalloutView(
                systemImage: "doc.text",
                title: "No document selected",
                message: "Select a note from the list to read it and pull out vocabulary."
            )
        }
    }

    // MARK: - Menus

    private var addMenu: some View {
        Menu {
            Button { importing = true } label: {
                Label("Import Files…", systemImage: "doc.badge.plus")
            }
            Button { pasting = true } label: {
                Label("Paste Text…", systemImage: "doc.on.clipboard")
            }
            Button { createFolder(parent: nil) } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
            Divider()
            Button { navigator.showingSources = true } label: {
                Label(driveOffered ? "Google Drive & Sync…" : "Sync & Sources…",
                      systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .help("Add notes or folders")
    }

    private var viewMenu: some View {
        Menu {
            Picker("Show", selection: $layout) {
                ForEach(LibraryLayout.allCases) { option in
                    Label(option.label, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.inline)
            Picker("Sort by", selection: $noteSort) {
                ForEach(NoteSortOrder.allCases) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("View options", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("Show notes by date or by folder, and change their order")
    }

    // MARK: - Actions

    private func importFiles(_ urls: [URL]) {
        Task {
            // A Google token lets `.gdoc` shortcut files (macOS) resolve private docs.
            let token = await googleAuth.validAccessToken()
            let outcome = await processor.importFiles(urls, googleToken: token)
            if let last = outcome.imported.last { selection = [last] }
            if !outcome.failures.isEmpty {
                importError = outcome.failures.joined(separator: "\n")
            }
            duplicates = outcome.duplicates
        }
    }

    private func importDuplicates() {
        let added = processor.add(duplicates)
        duplicates = []
        if let last = added.last { selection = [last] }
    }

    private var duplicatesTitle: String {
        guard let first = duplicates.first else { return "" }
        return duplicates.count == 1
            ? "“\(first.title)” is already in your Library"
            : "\(duplicates.count) of these notes are already in your Library"
    }

    private var duplicatesMessage: String {
        let names = duplicates.count == 1 ? "" : duplicates.map { "“\($0.title)”" }.joined(separator: ", ") + "\n\n"
        return names + "Importing again adds a second copy, with its own flashcards and study progress."
    }

    // MARK: - Folders

    /// Create a folder under `parent` (nil = top level), reveal it, and open the
    /// rename prompt so the user can name it immediately.
    private func createFolder(parent: NoteFolder?) {
        let folder = NoteFolder(name: "New Folder", parent: parent)
        context.insert(folder)
        try? context.save()
        if let parent { expandedFolders.insert(parent.persistentModelID) }
        beginRename(folder)
    }

    /// Create a folder containing `docs`, then open the rename prompt. The folder
    /// is placed alongside the notes: under their shared parent when they all live
    /// in the same folder, otherwise at the top level.
    private func createFolder(withSelection docs: [StudyDocument]) {
        guard !docs.isEmpty else { return }
        let parents = Set(docs.map { $0.folder?.persistentModelID })
        let parent = parents.count == 1 ? docs.first?.folder : nil
        let folder = NoteFolder(name: "New Folder", parent: parent)
        context.insert(folder)
        for doc in docs { doc.folder = folder }
        try? context.save()
        if let parent { expandedFolders.insert(parent.persistentModelID) }
        expandedFolders.insert(folder.persistentModelID)
        beginRename(folder)
    }

    private func beginRename(_ folder: NoteFolder) {
        renameText = folder.name
        renamingFolder = folder
    }

    /// Open a note in its own standalone reader window (macOS; see the
    /// `note-reader` `WindowGroup` in `LangCoachApp`).
    /// Shows the note another section asked for (`AppNavigator.show(_:)`):
    /// selected beside the list when wide, pushed when narrow.
    private func revealRequestedNote(wide: Bool) {
        guard let doc = navigator.revealNote else { return }
        navigator.revealNote = nil
        search = ""
        selection = [doc]
        if !wide { pushedNote = doc }
    }

    private func openNote(_ doc: StudyDocument) {
        #if os(macOS)
        openWindow(id: "note-reader", value: doc.persistentModelID)
        #endif
    }
}

/// A sheet for adding a note by pasting its text — the fastest way to get a
/// lesson onto a phone.
struct PasteNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(NoteProcessor.self) private var processor

    @State private var title = ""
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title (e.g. Lesson 12)", text: $title)
                Section("Note text") {
                    TextEditor(text: $text)
                        .frame(minHeight: 220)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Paste a note")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        processor.addNote(
                            title: trimmedTitle.isEmpty ? "Note \(Date().formatted(date: .abbreviated, time: .omitted))" : trimmedTitle,
                            text: text.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .sheetFrame(width: 520, height: 480)
    }
}
