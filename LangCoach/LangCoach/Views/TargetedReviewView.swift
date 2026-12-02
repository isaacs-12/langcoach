import SwiftData
import SwiftUI

/// Focused review of a single lesson. It offers two self-study modes —
/// conversation and translation — both LOCKED to this lesson so practice drills
/// exactly what the lesson taught: the coach steers the chat toward the
/// lesson's grammar, and translation sentences are built from its vocabulary.
///
/// On macOS it lives in its own window (`TargetedReviewWindow`); on iOS it is
/// pushed from the note. The two modes are mutually exclusive views (switching
/// resets the active one), which keeps each mode's toolbar contributions from
/// colliding.
struct TargetedReviewView: View {
    let doc: StudyDocument

    @State private var mode: Mode = .conversation

    enum Mode: String, CaseIterable, Identifiable {
        case conversation, translation

        var id: String { rawValue }
        var label: String { self == .conversation ? "Conversation" : "Translation" }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch mode {
            case .conversation:
                ConversationView(lesson: doc)
                    .id("conversation") // fresh state per mode switch
            case .translation:
                TranslateView(lesson: doc)
                    .id("translation")
            }
        }
        .inlineNavigationTitle()
    }

    private var header: some View {
        // Title beside the mode switch when it fits; otherwise the switch goes
        // under the title, so a long lesson name isn't cut to a few letters.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                titleBlock(lines: 1)
                Spacer(minLength: 12)
                modePicker
            }
            VStack(alignment: .leading, spacing: 8) {
                titleBlock(lines: 2)
                modePicker
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func titleBlock(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Reviewing")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(doc.title)
                .font(.headline)
                .lineLimit(lines)
        }
    }

    private var modePicker: some View {
        Picker("Mode", selection: $mode) {
            ForEach(Mode.allCases) { m in
                Text(m.label).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

#if os(macOS)
/// Window wrapper: resolves the lesson by its `PersistentIdentifier` (the value
/// the `lesson-review` `WindowGroup` is keyed on) so re-opening the same lesson
/// reuses its window instead of piling up duplicates.
struct TargetedReviewWindow: View {
    let documentID: PersistentIdentifier

    @Environment(\.modelContext) private var context

    var body: some View {
        Group {
            if let doc = context.model(for: documentID) as? StudyDocument {
                NavigationStack {
                    TargetedReviewView(doc: doc)
                }
            } else {
                CalloutView(
                    systemImage: "doc.questionmark",
                    title: "Lesson unavailable",
                    message: "This note may have been deleted from your library."
                )
            }
        }
        .frame(minWidth: 640, minHeight: 560)
    }
}
#endif
