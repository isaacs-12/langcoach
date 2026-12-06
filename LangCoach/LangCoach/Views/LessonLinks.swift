import SwiftData
import SwiftUI

/// On a lesson: opens the flashcards made from it — straight to the deck when
/// there's one, a menu when its cards went to several. Hidden when there are none.
struct LessonDecksButton: View {
    let doc: StudyDocument
    /// Drawn as an `ActionTileStyle` tile (the iPhone action bar) rather than a
    /// bordered button.
    var tile = false

    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        let decks = doc.studyDecks
        let count = doc.allFlashcards.count
        if decks.count == 1, let deck = decks.first {
            styled(Button { navigator.show(deck) } label: { label(count) })
                .help("Open “\(deck.name)” in Flashcards")
        } else if decks.count > 1 {
            styled(Menu {
                ForEach(decks) { deck in
                    Button(deck.name) { navigator.show(deck) }
                }
            } label: {
                label(count)
            }
            .menuStyle(.button))
            .help("Open a deck made from this lesson")
        }
    }

    @ViewBuilder
    private func styled(_ content: some View) -> some View {
        if tile {
            content.buttonStyle(ActionTileStyle())
        } else {
            content.buttonStyle(.bordered).fixedSize()
        }
    }

    /// The card count, where there's room for it (not in a narrow tile).
    private func label(_ count: Int) -> some View {
        Label(count > 0 && !tile ? "Flashcards (\(count))" : "Flashcards", systemImage: "rectangle.stack")
    }
}

/// On a deck or card: a tappable link back to the lesson it came from.
struct LessonLink: View {
    let doc: StudyDocument
    var compact = false
    /// Replaces the lesson's title, e.g. "Open lesson" when the title is
    /// already on screen as the deck's name.
    var title: String? = nil

    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        Button { navigator.show(doc) } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                Text(title ?? doc.title).lineLimit(1)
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
    var deckName = ""

    var body: some View {
        if lessons.count == 1, let lesson = lessons.first, lesson.title == deckName {
            // The deck is named after its lesson: don't repeat the name.
            LessonLink(doc: lesson, title: "Open lesson")
        } else if !lessons.isEmpty {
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
