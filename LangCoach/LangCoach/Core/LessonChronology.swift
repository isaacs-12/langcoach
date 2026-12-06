import Foundation

/// Orders flashcards and decks by when their material was *taught*, not when
/// the cards happened to be made. Cards extracted today from a 2022 lesson
/// belong with 2022; cards made by hand belong to the day they were made.
enum LessonChronology {
    /// A card's place in time: its lesson's date when it came from one,
    /// otherwise when it was created.
    static func cardDate(lesson: Date?, created: Date) -> Date {
        lesson ?? created
    }

    /// A deck's place in time. A deck made from a lesson sorts by the newest
    /// lesson among it and its cards (a lesson deck can collect cards from later
    /// lessons too); any other deck sorts by when it was created.
    static func deckDate(ownLesson: Date?, cardLessons: [Date], created: Date) -> Date {
        guard let ownLesson else { return created }
        return cardLessons.reduce(ownLesson, max)
    }

    /// Whether `a` comes before `b` newest-first: by place in time, then by
    /// creation date so cards from the same lesson keep a stable order.
    static func newerFirst(_ a: (date: Date, created: Date), _ b: (date: Date, created: Date)) -> Bool {
        a.date != b.date ? a.date > b.date : a.created > b.created
    }

    /// Whether `a` comes before `b` oldest-first (natural reading order).
    static func olderFirst(_ a: (date: Date, created: Date), _ b: (date: Date, created: Date)) -> Bool {
        a.date != b.date ? a.date < b.date : a.created < b.created
    }
}
