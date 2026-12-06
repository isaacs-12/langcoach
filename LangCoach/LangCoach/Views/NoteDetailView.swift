import SwiftData
import SwiftUI

/// Reads one note and launches practice from it. Used as the Library's detail
/// pane on macOS and as a pushed screen on iOS.
struct NoteDetailView: View {
    @Bindable var doc: StudyDocument

    @Environment(\.openWindow) private var openWindow
    @Environment(Coach.self) private var coach
    @Environment(NoteProcessor.self) private var processor

    @State private var extracting = false
    @State private var reviewing = false
    @AppStorage("reader.fontScale") private var fontScale = 1.0
    @AppStorage("library.memoryExpanded") private var memoryExpanded = true

    private var sentenceCount: Int { (doc.sentences ?? []).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            PaneHeader(systemImage: "doc.text.fill", title: doc.title, subtitle: doc.sourceFilename) {
                Button {
                    openWindow(id: "note-reader", value: doc.persistentModelID)
                } label: {
                    Label("Open", systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Open this note in its own reader window")
                reviewButton.controlSize(.large)
                LessonDecksButton(doc: doc).controlSize(.large)
                extractButton.controlSize(.large)
            }
            .padding()
            Divider()
            #else
            // Full labels when they fit; short ones on a narrow iPhone.
            ViewThatFits(in: .horizontal) {
                actionRow(compact: false)
                actionRow(compact: true)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()
            #endif
            memorySection
            noteBody
        }
        .navigationTitle(doc.title)
        .inlineNavigationTitle()
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    fontScale = max(0.7, fontScale - 0.1)
                } label: {
                    Label("Smaller text", systemImage: "textformat.size.smaller")
                }
                Button {
                    fontScale = min(2.2, fontScale + 0.1)
                } label: {
                    Label("Larger text", systemImage: "textformat.size.larger")
                }
            }
        }
        .navigationDestination(isPresented: $reviewing) {
            TargetedReviewView(doc: doc)
        }
        #endif
        .sheet(isPresented: $extracting) {
            VocabExtractionSheet(document: doc)
        }
    }

    #if os(iOS)
    private func actionRow(compact: Bool) -> some View {
        HStack(spacing: 10) {
            reviewButton(compact: compact).fixedSize()
            LessonDecksButton(doc: doc, compact: compact).fixedSize()
            extractButton(compact: compact).fixedSize()
            Spacer(minLength: 0)
        }
    }
    #endif

    private var reviewButton: some View { reviewButton(compact: false) }
    private var extractButton: some View { extractButton(compact: false) }

    private func reviewButton(compact: Bool) -> some View {
        Button {
            #if os(macOS)
            openWindow(id: "lesson-review", value: doc.persistentModelID)
            #else
            reviewing = true
            #endif
        } label: {
            Label(compact ? "Review" : "Review lesson", systemImage: "graduationcap")
        }
        .buttonStyle(.bordered)
        .help("Practice conversation and translation focused on this lesson")
    }

    private func extractButton(compact: Bool) -> some View {
        Button {
            extracting = true
        } label: {
            Label(compact ? "Extract" : "Extract vocab", systemImage: "sparkles")
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .disabled(!coach.canUseAI)
    }

    @ViewBuilder
    private var noteBody: some View {
        if let data = doc.formattedData {
            RichTextView(data: data, fontScale: fontScale, paper: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                Text(doc.text)
                    .font(.system(size: 16 * fontScale))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .background(Color.paper)
        }
    }

    // MARK: - Study memory

    private var memorySection: some View {
        let isDistilling = processor.isDistilling(doc)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { memoryExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(memoryExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                        Image(systemName: "brain.head.profile").foregroundStyle(Theme.accent)
                        Text("Study memory").font(.headline)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if isDistilling {
                    ProgressView().controlSize(.small)
                } else {
                    Button(doc.hasMemory ? "Regenerate" : "Generate") {
                        processor.lastError = nil
                        processor.distill([doc], force: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!coach.canUseCloudAI)
                }
            }
            if memoryExpanded {
                if doc.hasMemory {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(doc.studyMemory)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !doc.themes.isEmpty {
                                FlowLayout(spacing: 6) {
                                    ForEach(doc.themes, id: \.self) { theme in
                                        Text(theme)
                                            .font(.caption.weight(.medium))
                                            .padding(.vertical, 4)
                                            .padding(.horizontal, 10)
                                            .background(Theme.accent.opacity(0.14), in: Capsule())
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.trailing, 4)
                    }
                    // Bounded so a long vocab list scrolls instead of crowding
                    // out the note itself.
                    .frame(maxHeight: 220)
                } else {
                    Text(memoryPlaceholder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                offlineSentencesRow
                if let error = processor.lastError {
                    Text(error).font(.caption).foregroundStyle(Theme.danger)
                }
            }
        }
        .padding()
        .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .padding([.horizontal, .top])
        .padding(.bottom, 10)
    }

    private var memoryPlaceholder: String {
        switch coach.readiness {
        case .ready:
            return "A compact summary of this lesson's vocabulary and grammar, used to ground conversation and translation practice. Generated automatically."
        case .notConfigured:
            return "Set up AI coaching in Settings to distill this note into practice context."
        case .offline, .onDevice:
            return "The study memory will be generated when you're back online."
        }
    }

    private var offlineSentencesRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
            Text(sentenceCount == 0
                 ? "No offline sentences for this lesson yet"
                 : "\(sentenceCount) offline practice sentences")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if processor.packProgress != nil {
                ProgressView().controlSize(.small)
            } else {
                Button(sentenceCount == 0 ? "Download" : "Add more") {
                    processor.lastError = nil
                    Task { await processor.buildOfflinePack(for: [doc]) }
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .disabled(!coach.canUseCloudAI)
            }
        }
    }
}
