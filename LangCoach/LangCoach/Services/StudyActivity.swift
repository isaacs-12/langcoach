import Foundation
import SwiftData

/// Records what the learner did today, feeding the streak and daily-goal ring.
@MainActor
enum StudyActivity {
    enum Kind { case cardReview, drillAnswer, sentence, message }

    /// A stable per-install identifier, so each device updates only its own
    /// `StudyDay` rows (see that model for why).
    static let deviceID: String = {
        let key = "study.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }()

    static func record(_ kind: Kind, count: Int = 1, in context: ModelContext) {
        let day = StudyStreak.dayKey(for: .now)
        let device = deviceID
        var descriptor = FetchDescriptor<StudyDay>(predicate: #Predicate { $0.day == day && $0.deviceID == device })
        descriptor.fetchLimit = 1
        let record: StudyDay
        if let existing = try? context.fetch(descriptor).first {
            record = existing
        } else {
            record = StudyDay(day: day, deviceID: device)
            context.insert(record)
        }
        switch kind {
        case .cardReview: record.cardReviews += count
        case .drillAnswer: record.drillAnswers += count
        case .sentence: record.sentences += count
        case .message: record.messages += count
        }
        record.updatedAt = .now
        try? context.save()
    }

    /// Aggregates per-device rows into per-day totals.
    static func totals(_ days: [StudyDay]) -> [String: Int] {
        days.reduce(into: [:]) { $0[$1.day, default: 0] += $1.total }
    }
}
