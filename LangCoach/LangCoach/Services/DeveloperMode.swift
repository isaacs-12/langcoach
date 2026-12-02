import Foundation

/// Hidden developer mode: shows tools meant for whoever maintains the app — the
/// Korean check — rather than the tutor and students (a check run costs about
/// 70 AI requests). A per-device setting, off by default, toggled by switching
/// between Today and Library 4 times within 2 seconds (iPhone tabs, or the
/// iPad/Mac sidebar). When it's on, Settings › Tools has a switch to turn it off.
enum DeveloperMode {
    /// `@AppStorage` key (UserDefaults, per device).
    static let key = "developerMode"

    static let unlockSwitches = 4
    static let unlockWindow: TimeInterval = 2

    static func message(enabled: Bool) -> String {
        enabled
            ? "Developer mode is on. The Korean check is in Settings › Tools."
            : "Developer mode is off."
    }
}

/// Counts unlock steps (Today ⇄ Library switches). Any other step resets it;
/// enough qualifying steps inside the time window complete it.
struct DeveloperModeUnlock {
    private var steps: [Date] = []

    /// Records a step and returns true when this one completes the unlock.
    mutating func register(qualifying: Bool, at now: Date = .now) -> Bool {
        guard qualifying else {
            steps = []
            return false
        }
        steps = steps.filter { now.timeIntervalSince($0) < DeveloperMode.unlockWindow } + [now]
        guard steps.count >= DeveloperMode.unlockSwitches else { return false }
        steps = []
        return true
    }
}
