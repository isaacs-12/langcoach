import Foundation

/// Spots a file being imported a second time, so the Library can ask before
/// adding a copy. (Drive folder sync and the Mac's folder mirror key notes by
/// source path and never duplicate; picking or dropping files has no such key.)
enum NoteDuplicates {
    /// What a note is compared on.
    struct Fingerprint: Sendable {
        var title: String
        var filename: String
        var text: String
    }

    /// Whether `incoming` looks like the same note as `existing`: the same text
    /// (ignoring spacing and line breaks), or the same file under the same title
    /// — an edited copy of a note that's already there.
    static func isDuplicate(_ incoming: Fingerprint, of existing: Fingerprint) -> Bool {
        let text = normalized(incoming.text)
        if !text.isEmpty, text == normalized(existing.text) { return true }
        let file = incoming.filename.trimmingCharacters(in: .whitespaces)
        return !file.isEmpty
            && file.caseInsensitiveCompare(existing.filename.trimmingCharacters(in: .whitespaces)) == .orderedSame
            && normalized(incoming.title).caseInsensitiveCompare(normalized(existing.title)) == .orderedSame
    }

    /// The first of `existing` that `incoming` duplicates, by index.
    static func firstMatch(for incoming: Fingerprint, in existing: [Fingerprint]) -> Int? {
        existing.firstIndex { isDuplicate(incoming, of: $0) }
    }

    /// Whitespace runs collapsed to one space, ends trimmed.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
