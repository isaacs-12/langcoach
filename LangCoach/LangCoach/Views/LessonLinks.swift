import SwiftData
import SwiftUI

/// On a lesson: opens the flashcards made from it — straight to the deck when
/// there's one, a menu when its cards went to several. Hidden when there are none.
struct LessonDecksButton: View {
    let doc: StudyDocument
    /// "Cards" instead of "Flashcards", for a narrow row of buttons.
    var compact = false

    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        let decks = doc.studyDecks
        let count = doc.allFlashcards.count
        if decks.count == 1, let deck = decks.first {
            Button { navigator.show(deck) } label: { label(count) }
                .buttonStyle(.bordered)
                .help("Open “\(deck.name)” in Flashcards")
        } else if decks.count > 1 {
            Menu {
                ForEach(decks) { deck in
                    Button(deck.name) { navigator.show(deck) }
                }
            } label: {
                label(count)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .fixedSize()
            .help("Open a deck made from this lesson")
        }
    }

    private func label(_ count: Int) -> some View {
        let name = compact ? "Cards" : "Flashcards"
        return Label(count > 0 ? "\(name) (\(count))" : name, systemImage: "rectangle.stack")
    }
}

/// On a deck or card: a tappable link back to the lesson it came from.
struct LessonLink: View {
    let doc: StudyDocument
    var compact = false

    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        Button { navigator.show(doc) } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                Text(doc.title).lineLimit(1)
                if !compact {
                    Text("· \(doc.lessonDate.formatted(date: .abbreviated, time: .omitted))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(compact ? .caption2 : .caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .help("Open the lesson “\(doc.title)”")
    }
}

/// A row of links to every lesson a deck draws from.
struct DeckLessonsStrip: View {
    let lessons: [StudyDocument]

    var body: some View {
        if !lessons.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    Text(lessons.count == 1 ? "From lesson" : "From lessons")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(lessons) { LessonLink(doc: $0) }
                }
            }
        }
    }
}
