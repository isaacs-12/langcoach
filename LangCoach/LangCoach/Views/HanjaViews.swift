import SwiftData
import SwiftUI

/// A character to show on its own page. Identifiable so it can drive a sheet.
struct HanjaRoute: Identifiable, Hashable {
    let character: String
    var id: String { character }
}

extension Text {
    /// Hanja tagged as Korean, so the system picks Korean glyph forms rather
    /// than Chinese or Japanese ones.
    init(hanja string: String) {
        var attributed = AttributedString(string)
        attributed.languageIdentifier = "ko"
        self.init(attributed)
    }
}

// MARK: - The hanja line

/// A word's hanja with a chip per character ("學校  學 learn  校 school") — the
/// one line of hanja the word peek and the back of a card show in Hanja mode.
struct HanjaLine: View {
    let hanja: String
    var onSelect: ((String) -> Void)? = nil

    @Query private var records: [HanjaCharacter]

    var body: some View {
        let known = HanjaStore.records(records)
        FlowLayout(spacing: 6) {
            Text(hanja: hanja)
                .font(.system(.title3, design: .serif).weight(.semibold))
                .padding(.trailing, 4)
            ForEach(Hanja.characters(in: hanja), id: \.self) { character in
                let gloss = known[character]?.shortGloss ?? ""
                if let onSelect {
                    Button { onSelect(character) } label: { chip(character, gloss: gloss) }
                        .buttonStyle(.plain)
                        .help("Open \(character)")
                        .accessibilityLabel(gloss.isEmpty ? character : "\(character), \(gloss)")
                } else {
                    chip(character, gloss: gloss)
                }
            }
        }
    }

    private func chip(_ character: String, gloss: String) -> some View {
        HStack(spacing: 4) {
            Text(hanja: character).font(.system(.callout, design: .serif).weight(.bold))
            if !gloss.isEmpty { Text(gloss).font(.caption.weight(.semibold)) }
        }
        .padding(.vertical, 5).padding(.horizontal, 10)
        .foregroundStyle(Theme.accent)
        .background(Theme.accent.opacity(0.12), in: Capsule())
        .contentShape(Capsule())
    }
}

// MARK: - Character page

/// Everything about one character: its reading and meaning, the learner's
/// words that use it, and their words that sound alike but use a different one.
struct HanjaCharacterView: View {
    let character: String

    @Query private var cards: [Flashcard]
    @Query private var records: [HanjaCharacter]

    var body: some View {
        let record = HanjaStore.records(records)[character]
        let index = HanjaIndex(HanjaStore.rootWords(cards))
        let words = index.words(for: character)
        let reading = record?.reading.nilIfEmpty
            ?? words.lazy.compactMap { HanjaIndex.syllable(of: character, in: $0) }.first ?? ""
        let alikes = reading.isEmpty ? [] : index.soundAlikes(of: character, reading: reading)

        VStack(alignment: .leading, spacing: 20) {
            header(record: record, reading: reading)
            if words.count >= HanjaIndex.rootThreshold, let record {
                Text(status(record))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10).padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 0) {
                FieldLabel(text: "In your words · \(words.count)").padding(.bottom, 6)
                ForEach(words, id: \.korean) { word in
                    wordRow(word.korean, hanja: word.hanja, english: word.english)
                }
                if words.count < HanjaIndex.rootThreshold {
                    Text(words.isEmpty
                         ? "None of your cards use it yet."
                         : "In 1 of your words so far. It becomes a root at 2.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
            }
            if !alikes.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    FieldLabel(text: "Same sound, different root").padding(.bottom, 6)
                    ForEach(alikes, id: \.word.korean) { alike in
                        wordRow(alike.word.korean, hanja: alike.word.hanja, english: alike.word.english,
                                tag: alike.character.isEmpty ? "native" : nil)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(record: HanjaCharacter?, reading: String) -> some View {
        HStack(spacing: 16) {
            Text(hanja: character)
                .font(.system(size: 60, weight: .bold, design: .serif))
                .frame(width: 92, height: 92)
                .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(reading).font(.system(.title, design: .rounded).weight(.bold))
                if let record, !record.meaning.isEmpty {
                    Text(record.name).foregroundStyle(.secondary)
                }
                if let english = record?.english, !english.isEmpty {
                    Text(english).font(.headline)
                }
            }
        }
    }

    private func status(_ record: HanjaCharacter) -> String {
        if record.isNew { return "New · not studied yet" }
        if record.isDue { return "Due for review" }
        return "Next review in \(SRS.shortDuration(record.dueDate.timeIntervalSinceNow))"
    }

    /// A word with its hanja, this page's character picked out in the accent colour.
    private func wordRow(_ korean: String, hanja: String, english: String, tag: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(korean).font(.body.weight(.semibold))
            if !hanja.isEmpty {
                Text(highlighted(hanja)).font(.system(.callout, design: .serif))
            }
            if let tag {
                Text(tag).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(english).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func highlighted(_ hanja: String) -> AttributedString {
        var out = AttributedString()
        for ch in hanja {
            var piece = AttributedString(String(ch))
            piece.languageIdentifier = "ko"
            if String(ch) == character {
                piece.foregroundColor = Theme.accent
                piece.font = .system(.callout, design: .serif).weight(.bold)
            } else {
                piece.foregroundColor = .secondary
            }
            out += piece
        }
        return out
    }
}

/// The character page as a sheet, for opening from a card or from Today.
struct HanjaCharacterSheet: View {
    let character: String

    var body: some View {
        NavigationStack {
            ScrollView {
                HanjaCharacterView(character: character)
                    .padding(20)
            }
            .navigationTitle(character)
            .inlineNavigationTitle()
            .sheetCloseButton()
        }
        .sheetFrame(width: 460, height: 580)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
