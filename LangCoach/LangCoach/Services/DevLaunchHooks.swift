#if DEBUG
import SwiftData
import SwiftUI

/// Debug-build launch flags for checking UI and model quality without clicking:
///   --show-setup            open the AI setup sheet
///   --show-eval             open the Korean check (window on Mac, sheet on iOS)
///   --korean-eval <path>    run the Korean check on the active provider,
///                           write the Markdown report to <path>, then quit
///   --lesson <file>         (repeatable) add a lesson file to --korean-eval's
///                           "Your lessons" check
///   --provider <kind>       run --korean-eval on this provider (gemini,
///                           openrouter, onDevice, claude, openai) with its default
///                           models; the saved provider is restored afterwards
///   --hanja-demo            turn Hanja mode on and add a "Hanja demo" deck whose
///                           cards and characters are already filled in, to see
///                           Roots, the card back and root drills with no AI
@MainActor
enum DevLaunchHooks {
    private static var didRun = false

    static func run(coach: Coach, navigator: AppNavigator, context: ModelContext) {
        guard !didRun else { return }
        didRun = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--show-setup") { coach.isShowingSetup = true }
        if args.contains("--show-eval") { navigator.showingKoreanCheck = true }
        if args.contains("--hanja-demo") { seedHanjaDemo(in: context) }
        if let i = args.firstIndex(of: "--korean-eval"), i + 1 < args.count {
            let path = args[i + 1]
            let lessons = args.indices.dropLast()
                .filter { args[$0] == "--lesson" }
                .compactMap { idx -> (title: String, annotated: String)? in
                    guard let doc = try? DocumentImporter.extract(from: URL(fileURLWithPath: args[idx + 1])) else { return nil }
                    return (doc.title, doc.formatted.flatMap(DocumentImporter.boldAnnotatedText(fromRTF:)) ?? doc.text)
                }
            let saved = (coach.providerKind, coach.model, coach.quickModel)
            if let p = args.firstIndex(of: "--provider"), p + 1 < args.count,
               let kind = LLMProviderKind(rawValue: args[p + 1]) {
                coach.switchProvider(to: kind)
            }
            Task {
                let run = await KoreanEvalRunner.shared.run(coach: coach, extra: KoreanEval.lessonCases(lessons))
                coach.providerKind = saved.0
                coach.model = saved.1
                coach.quickModel = saved.2
                let report = run?.markdown ?? "Korean check didn't run."
                try? report.write(toFile: path, atomically: true, encoding: .utf8)
                #if os(macOS)
                NSApp.terminate(nil)
                #else
                exit(0)
                #endif
            }
        }
    }

    /// A small deck with hanja already looked up — once; reruns add nothing.
    private static func seedHanjaDemo(in context: ModelContext) {
        UserDefaults.standard.set(true, forKey: HanjaMode.key)
        let seed = "dev.hanja-demo"
        let existing = (try? context.fetch(FetchDescriptor<Deck>(predicate: #Predicate { $0.seedID == seed }))) ?? []
        guard existing.isEmpty else { return }
        let deck = Deck(name: "Hanja demo", detail: "Seeded by --hanja-demo", seedID: seed)
        context.insert(deck)
        let words: [(String, String, String)] = [
            ("학교", "school", "學校"), ("학생", "student", "學生"), ("대학교", "university", "大學校"),
            ("대학생", "university student", "大學生"), ("과학", "science", "科學"), ("방학", "school vacation", "放學"),
            ("선생님", "teacher", "先生님"), ("생일", "birthday", "生日"), ("인생", "life", "人生"),
            ("한국", "Korea", "韓國"), ("매일", "every day", "每日"), ("일요일", "Sunday", "日曜日"),
            ("학대", "abuse", "虐待"), ("오늘", "today", ""), ("사랑", "love", ""), ("공부하다", "to study", "工夫하다"),
        ]
        for (korean, english, hanja) in words {
            let card = Flashcard(korean: korean, english: english, deck: deck)
            card.hanja = hanja
            card.hanjaChecked = true
            context.insert(card)
        }
        HanjaStore.upsert([
            HanjaCharInfo(hanja: "學", reading: "학", meaning: "배울", english: "learn, study"),
            HanjaCharInfo(hanja: "校", reading: "교", meaning: "학교", english: "school"),
            HanjaCharInfo(hanja: "生", reading: "생", meaning: "날", english: "life, be born"),
            HanjaCharInfo(hanja: "大", reading: "대", meaning: "큰", english: "big"),
            HanjaCharInfo(hanja: "科", reading: "과", meaning: "과목", english: "subject"),
            HanjaCharInfo(hanja: "放", reading: "방", meaning: "놓을", english: "release"),
            HanjaCharInfo(hanja: "先", reading: "선", meaning: "먼저", english: "first, ahead"),
            HanjaCharInfo(hanja: "日", reading: "일", meaning: "날", english: "day, sun"),
            HanjaCharInfo(hanja: "人", reading: "인", meaning: "사람", english: "person"),
            HanjaCharInfo(hanja: "韓", reading: "한", meaning: "한국", english: "Korea"),
            HanjaCharInfo(hanja: "國", reading: "국", meaning: "나라", english: "country"),
            HanjaCharInfo(hanja: "每", reading: "매", meaning: "매양", english: "every"),
            HanjaCharInfo(hanja: "曜", reading: "요", meaning: "빛날", english: "weekday"),
            HanjaCharInfo(hanja: "虐", reading: "학", meaning: "모질", english: "cruel"),
            HanjaCharInfo(hanja: "待", reading: "대", meaning: "기다릴", english: "wait, treat"),
            HanjaCharInfo(hanja: "工", reading: "공", meaning: "장인", english: "work, craft"),
            HanjaCharInfo(hanja: "夫", reading: "부", meaning: "지아비", english: "man"),
        ], in: context)
        try? context.save()
    }
}
#endif
