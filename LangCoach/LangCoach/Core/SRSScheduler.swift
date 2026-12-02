import Foundation

/// How well the user recalled a card during review.
enum ReviewGrade: Int, CaseIterable, Identifiable, Sendable {
    case again = 0   // forgot
    case hard = 1
    case good = 2
    case easy = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .again: return "Again"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }

    var symbol: String {
        switch self {
        case .again: return "arrow.counterclockwise"
        case .hard: return "tortoise"
        case .good: return "checkmark"
        case .easy: return "hare"
        }
    }
}

/// The scheduling state of one card, independent of how it's persisted. Keeping
/// the algorithm on a plain value type (rather than the SwiftData model) makes
/// it unit-testable and lets button captions preview an outcome without
/// constructing throwaway model objects.
struct SRSState: Equatable, Sendable {
    var dueDate: Date
    /// Inter-repetition interval in days.
    var intervalDays: Double = 0
    /// Ease factor (SM-2), starts at 2.5.
    var ease: Double = 2.5
    /// Number of successful repetitions in a row.
    var reps: Int = 0
    /// Number of times the card has lapsed (been forgotten).
    var lapses: Int = 0
    var lastReviewed: Date? = nil
}

/// SM-2 based spaced-repetition scheduler.
///
/// Adapted from the classic SuperMemo-2 algorithm with a four-button grading
/// scheme similar to Anki.
enum SRS {
    static let minEase = 1.3
    /// How soon a forgotten card comes back.
    static let lapseDelay: TimeInterval = 10 * 60

    /// The state a card moves to when reviewed with `grade` at `now`.
    static func next(_ grade: ReviewGrade, from state: SRSState, now: Date = Date()) -> SRSState {
        var s = state
        if grade == .again {
            // Lapse: reset reps, shrink ease, show again soon.
            s.reps = 0
            s.lapses += 1
            s.ease = max(minEase, s.ease - 0.20)
            s.intervalDays = 0
            s.dueDate = now.addingTimeInterval(lapseDelay)
        } else {
            switch grade {
            case .hard: s.ease = max(minEase, s.ease - 0.15)
            case .easy: s.ease += 0.15
            case .good, .again: break
            }
            let nextInterval: Double
            switch s.reps {
            case 0:
                nextInterval = grade == .easy ? 4 : 1
            case 1:
                nextInterval = grade == .easy ? 6 : 3
            default:
                let multiplier = grade == .hard ? 1.2 : s.ease
                nextInterval = s.intervalDays * multiplier * (grade == .easy ? 1.3 : 1.0)
            }
            s.reps += 1
            s.intervalDays = max(1, nextInterval)
            s.dueDate = now.addingTimeInterval(s.intervalDays * 86_400)
        }
        s.lastReviewed = now
        return s
    }

    /// Short caption ("10m", "3d", "2mo") for when a card would next appear if
    /// graded `grade` right now.
    static func intervalLabel(_ grade: ReviewGrade, from state: SRSState, now: Date = Date()) -> String {
        let seconds = next(grade, from: state, now: now).dueDate.timeIntervalSince(now)
        return shortDuration(seconds)
    }

    static func shortDuration(_ seconds: TimeInterval) -> String {
        if seconds < 3600 { return "\(max(1, Int((seconds / 60).rounded())))m" }
        if seconds < 86_400 { return "\(Int((seconds / 3600).rounded()))h" }
        let days = Int((seconds / 86_400).rounded())
        if days < 60 { return "\(days)d" }
        if days < 365 { return "\(Int((Double(days) / 30).rounded()))mo" }
        return String(format: "%.1fy", Double(days) / 365)
    }
}
