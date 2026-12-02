#if DEBUG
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
@MainActor
enum DevLaunchHooks {
    private static var didRun = false

    static func run(coach: Coach, navigator: AppNavigator) {
        guard !didRun else { return }
        didRun = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--show-setup") { coach.isShowingSetup = true }
        if args.contains("--show-eval") { navigator.showingKoreanCheck = true }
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
}
#endif
