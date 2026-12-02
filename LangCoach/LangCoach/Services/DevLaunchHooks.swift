#if DEBUG
import SwiftUI

/// Debug-build launch flags for checking UI and model quality without clicking:
///   --show-setup            open the AI setup sheet
///   --show-eval             open the Korean check window
///   --korean-eval <path>    run the Korean check on the active provider,
///                           write the Markdown report to <path>, then quit
@MainActor
enum DevLaunchHooks {
    private static var didRun = false

    static func run(coach: Coach, openWindow: OpenWindowAction) {
        guard !didRun else { return }
        didRun = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--show-setup") { coach.isShowingSetup = true }
        if args.contains("--show-eval") { openWindow(id: KoreanEvalView.windowID) }
        if let i = args.firstIndex(of: "--korean-eval"), i + 1 < args.count {
            let path = args[i + 1]
            Task {
                let run = await KoreanEvalRunner.shared.run(coach: coach)
                let report = run?.markdown ?? "Korean check didn't run."
                try? report.write(toFile: path, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
    }
}
#endif
