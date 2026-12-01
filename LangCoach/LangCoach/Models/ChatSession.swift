import Foundation
import SwiftData

/// A saved conversation-practice session. Persisting (and syncing) the
/// transcript is what lets a chat started on the Mac be continued on the phone.
///
/// The turns are stored as one JSON blob rather than a relationship: a
/// transcript is always read and written whole, and a single attribute syncs
/// atomically (last writer wins) instead of as dozens of loosely ordered records.
@Model
final class ChatSession {
    var title: String = ""
    var level: String = "beginner"
    var topic: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var turnsData: Data = Data()
    /// The lesson this chat is grounded in, if any (nil = free-form).
    var document: StudyDocument? = nil
    /// Whether this is a targeted lesson review (drills the lesson's grammar).
    var isLessonReview: Bool = false

    init(title: String, level: String, topic: String, document: StudyDocument?, isLessonReview: Bool) {
        self.title = title
        self.level = level
        self.topic = topic
        self.document = document
        self.isLessonReview = isLessonReview
    }

    var turns: [ChatTurn] {
        get { (try? JSONDecoder().decode([ChatTurn].self, from: turnsData)) ?? [] }
        set {
            turnsData = (try? JSONEncoder().encode(newValue)) ?? Data()
            updatedAt = .now
        }
    }

    var lastLine: String { turns.last?.text ?? "" }
}

/// One message in a conversation transcript.
struct ChatTurn: Identifiable, Codable, Equatable {
    enum Speaker: String, Codable { case me, coach }

    var id = UUID()
    var role: Speaker
    var text: String
    var translation: String? = nil
    var correction: CorrectionInfo? = nil
}

struct CorrectionInfo: Codable, Equatable {
    var corrected: String
    var note: String
}
