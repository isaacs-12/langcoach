import Foundation

/// Hidden developer mode: shows tools meant for whoever maintains the app — the
/// Korean check — rather than the tutor and students. A per-device setting, off
/// by default, toggled by a gesture nobody makes by accident:
/// - iPhone: switch between the Library and Settings tabs 4 times within 2 seconds.
/// - Mac: press ⌃⌥⌘D.
/// When it's on, Settings › Tools also has a switch to turn it off.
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

/// Counts unlock steps (e.g. Library ⇄ Settings tab switches). Any other step
/// resets it; enough qualifying steps inside the time window complete it.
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

#if os(macOS)
import AppKit
import Observation

/// The Mac's unlock: ⌃⌥⌘D anywhere in the app toggles developer mode.
@MainActor
@Observable
final class DeveloperModeShortcut {
    static let shared = DeveloperModeShortcut()

    /// Confirmation to show after a toggle; the main window presents it.
    var notice: String?
    @ObservationIgnored private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
            guard modifiers == [.command, .option, .control],
                  event.charactersIgnoringModifiers?.lowercased() == "d" else { return event }
            // Local monitors run on the main thread.
            MainActor.assumeIsolated { self?.toggle() }
            return nil
        }
    }

    private func toggle() {
        let defaults = UserDefaults.standard
        let enabled = !defaults.bool(forKey: DeveloperMode.key)
        defaults.set(enabled, forKey: DeveloperMode.key)
        notice = DeveloperMode.message(enabled: enabled)
    }
}
#endif
