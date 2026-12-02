import Foundation

/// Reads numbers aloud the way Korean does — which system (Sino-Korean vs.
/// native) depends on what is being counted. Entirely rule-based, so the number
/// trainer needs no network and no stored content.
enum KoreanNumbers {
    private static let sinoDigits = ["", "일", "이", "삼", "사", "오", "육", "칠", "팔", "구"]
    private static let sinoSmallUnits = ["", "십", "백", "천"]
    private static let sinoBigUnits = ["", "만", "억", "조"]

    private static let nativeOnes = ["", "하나", "둘", "셋", "넷", "다섯", "여섯", "일곱", "여덟", "아홉"]
    private static let nativeOnesCounter = ["", "한", "두", "세", "네", "다섯", "여섯", "일곱", "여덟", "아홉"]
    private static let nativeTens = ["", "열", "스물", "서른", "마흔", "쉰", "예순", "일흔", "여든", "아흔"]

    /// Sino-Korean reading (일, 이, 삼 …), used for money, dates, minutes, phone
    /// numbers, floors. Groups of four digits are separated by spaces
    /// ("삼만 오천"). Valid for 0 ..< 10^16.
    static func sino(_ value: Int) -> String {
        guard value != 0 else { return "영" }
        guard value > 0 else { return "마이너스 " + sino(-value) }
        var groups: [String] = []
        var remaining = value
        var bigIndex = 0
        while remaining > 0, bigIndex < sinoBigUnits.count {
            let chunk = remaining % 10_000
            if chunk > 0 {
                var text = sinoChunk(chunk)
                // 10,000 is 만, not 일만 (but 100,000,000 is 일억).
                if bigIndex == 1, chunk == 1 { text = "" }
                groups.append(text + sinoBigUnits[bigIndex])
            }
            remaining /= 10_000
            bigIndex += 1
        }
        return groups.reversed().joined(separator: " ")
    }

    /// One four-digit group: 3,502 → 삼천오백이. A leading 1 is silent before
    /// 십/백/천 (천, not 일천).
    private static func sinoChunk(_ chunk: Int) -> String {
        var out = ""
        var divisor = 1000
        for unitIndex in stride(from: 3, through: 0, by: -1) {
            let digit = (chunk / divisor) % 10
            if digit > 0 {
                if !(digit == 1 && unitIndex > 0) { out += sinoDigits[digit] }
                out += sinoSmallUnits[unitIndex]
            }
            divisor /= 10
        }
        return out
    }

    /// Native Korean reading (하나, 둘, 셋 …), valid for 1...99. `counter: true`
    /// gives the form used directly before a counter word (한, 두, 세, 네, 스무).
    static func native(_ value: Int, counter: Bool = false) -> String? {
        guard (1...99).contains(value) else { return nil }
        let tens = value / 10, ones = value % 10
        if counter, value == 20 { return "스무" }
        return nativeTens[tens] + (counter ? nativeOnesCounter : nativeOnes)[ones]
    }

    /// Reads each digit separately, as for phone numbers (0 → 공).
    static func digits(_ string: String) -> String {
        string.compactMap { ch -> String? in
            guard let d = ch.wholeNumberValue, ch.isASCII else { return nil }
            return d == 0 ? "공" : sinoDigits[d]
        }.joined()
    }

    /// Clock time: native hours + Sino minutes ("세 시 삼십 분"). `hour` is 1...12.
    static func time(hour: Int, minute: Int) -> String? {
        guard (1...12).contains(hour), (0...59).contains(minute),
              let h = native(hour, counter: true) else { return nil }
        return minute == 0 ? "\(h) 시" : "\(h) 시 \(sino(minute)) 분"
    }

    /// Calendar date: Sino month + day, with the irregular 유월 (June) and 시월 (October).
    static func date(month: Int, day: Int) -> String? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let monthText: String
        switch month {
        case 6: monthText = "유"
        case 10: monthText = "시"
        default: monthText = sino(month)
        }
        return "\(monthText)월 \(sino(day))일"
    }
}

/// One generated number-trainer question.
struct NumberDrillItem: Equatable, Sendable {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case price, time, counting, date, phone, plain

        var id: String { rawValue }

        var label: String {
            switch self {
            case .price: return "Prices"
            case .time: return "Clock times"
            case .counting: return "Counting things"
            case .date: return "Dates"
            case .phone: return "Phone numbers"
            case .plain: return "Plain numbers"
            }
        }

        var symbol: String {
            switch self {
            case .price: return "wonsign.circle"
            case .time: return "clock"
            case .counting: return "square.grid.3x3"
            case .date: return "calendar"
            case .phone: return "phone"
            case .plain: return "number"
            }
        }

        /// Which number system the category exercises — shown as a hint.
        var system: String {
            switch self {
            case .price, .date, .phone, .plain: return "Sino-Korean (일, 이, 삼…)"
            case .time: return "Native hours + Sino minutes"
            case .counting: return "Native Korean (하나, 둘, 셋…)"
            }
        }
    }

    var category: Category
    /// What the learner sees in "read it" mode, e.g. "₩15,000" or "3:30".
    var display: String
    /// The Korean reading, e.g. "만 오천 원".
    var korean: String
    /// Other readings that are also right (e.g. 영 vs 공).
    var alternates: [String] = []
    /// What the learner types in "hear it" mode — digits only, e.g. "15000" or "330".
    var numericAnswer: String
    /// A short English gloss for context ("3 bottles of beer").
    var gloss: String

    var acceptedKorean: [String] { [korean] + alternates }
}

enum NumberDrill {
    private static let counters: [(noun: String, counter: String, gloss: String)] = [
        ("사과", "개", "apples"), ("사람", "명", "people"), ("맥주", "병", "bottles of beer"),
        ("커피", "잔", "cups of coffee"), ("표", "장", "tickets"), ("책", "권", "books"),
        ("고양이", "마리", "cats"), ("물", "병", "bottles of water"),
    ]

    static func make<G: RandomNumberGenerator>(
        _ category: NumberDrillItem.Category, using rng: inout G
    ) -> NumberDrillItem {
        switch category {
        case .price:
            // Realistic price shapes: round hundreds up to a few hundred thousand won.
            let magnitudes = [(1, 9, 1_000), (1, 99, 500), (10, 300, 1_000), (1, 30, 10_000)]
            let shape = magnitudes.randomElement(using: &rng)!
            let amount = Int.random(in: shape.0...shape.1, using: &rng) * shape.2
            return NumberDrillItem(
                category: .price, display: "₩" + grouped(amount),
                korean: KoreanNumbers.sino(amount) + " 원",
                numericAnswer: String(amount), gloss: "\(grouped(amount)) won")
        case .time:
            let hour = Int.random(in: 1...12, using: &rng)
            let minute = [0, 5, 10, 15, 20, 30, 40, 45, 50].randomElement(using: &rng)!
            var alternates: [String] = []
            if minute == 30, let h = KoreanNumbers.native(hour, counter: true) {
                alternates.append("\(h) 시 반")
            }
            return NumberDrillItem(
                category: .time, display: String(format: "%d:%02d", hour, minute),
                korean: KoreanNumbers.time(hour: hour, minute: minute) ?? "",
                alternates: alternates,
                numericAnswer: "\(hour)" + String(format: "%02d", minute),
                gloss: String(format: "%d:%02d", hour, minute))
        case .counting:
            let item = counters.randomElement(using: &rng)!
            let n = Int.random(in: 1...24, using: &rng)
            let number = KoreanNumbers.native(n, counter: true) ?? ""
            return NumberDrillItem(
                category: .counting, display: "\(item.noun) × \(n)",
                korean: "\(item.noun) \(number) \(item.counter)",
                numericAnswer: String(n), gloss: "\(n) \(item.gloss)")
        case .date:
            let month = Int.random(in: 1...12, using: &rng)
            let day = Int.random(in: 1...28, using: &rng)
            return NumberDrillItem(
                category: .date, display: "\(month)/\(day)",
                korean: KoreanNumbers.date(month: month, day: day) ?? "",
                numericAnswer: "\(month)\(day)", gloss: "month \(month), day \(day)")
        case .phone:
            let a = Int.random(in: 1000...9999, using: &rng)
            let b = Int.random(in: 1000...9999, using: &rng)
            let display = "010-\(a)-\(b)"
            let groups = ["010", String(a), String(b)].map(KoreanNumbers.digits)
            return NumberDrillItem(
                category: .phone, display: display,
                korean: groups.joined(separator: " "),
                alternates: [groups.joined(separator: "에 ").replacingOccurrences(of: "공", with: "영"),
                             groups.joined(separator: " ").replacingOccurrences(of: "공", with: "영"),
                             groups.joined(separator: "에 ")],
                numericAnswer: "010\(a)\(b)", gloss: "a mobile number")
        case .plain:
            let ranges = [1...99, 100...999, 1_000...9_999, 10_000...999_999]
            let n = Int.random(in: ranges.randomElement(using: &rng)!, using: &rng)
            return NumberDrillItem(
                category: .plain, display: grouped(n), korean: KoreanNumbers.sino(n),
                numericAnswer: String(n), gloss: grouped(n))
        }
    }

    /// Thousands-separated without locale dependence (so tests are stable).
    static func grouped(_ value: Int) -> String {
        let digits = Array(String(abs(value)))
        var out = ""
        for (i, d) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(d)
        }
        return (value < 0 ? "-" : "") + out
    }

    /// Whether a typed numeric answer matches, ignoring separators ("15,000", "3:30").
    static func numericMatches(_ typed: String, _ item: NumberDrillItem) -> Bool {
        let digits = typed.filter { $0.isASCII && $0.isNumber }
        return !digits.isEmpty && digits == item.numericAnswer
    }
}
