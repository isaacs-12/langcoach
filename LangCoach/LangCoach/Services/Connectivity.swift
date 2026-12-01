import Foundation
import Network
import Observation

/// Tracks whether the device currently has a usable network path, so the app
/// can route AI requests (cloud vs. on-device), explain why something is
/// unavailable, and catch up on deferred work when the connection returns.
@MainActor
@Observable
final class Connectivity {
    private(set) var isOnline = true
    /// Bumped each time the device comes back online; observe to resume work.
    private(set) var reconnectCount = 0

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
                if online { self.reconnectCount += 1 }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.byisaacs.LangCoach.connectivity"))
    }

    deinit { monitor.cancel() }
}
