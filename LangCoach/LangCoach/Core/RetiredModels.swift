import Foundation

/// Model ids that providers have shut down, closed to new users, or replaced
/// with a newer family the app has moved to.
///
/// A model the user picked (or an old default) is saved per device, so after a
/// provider retires it every AI request fails with a 404 until someone edits
/// Settings. `Coach` swaps a retired saved choice for the provider's current
/// default at launch. Matching is by family prefix, so dated snapshots
/// (`gpt-4o-2024-08-06`) and variants (`gemini-2.5-flash-lite`) are covered.
public enum RetiredModels {
    static let prefixes = [
        "gemini-1.", "gemini-2.",               // 2.5 Flash/Pro shut down 2026-12-01; 2.5 Flash-Lite closed to new users
        "gpt-3.5", "gpt-4", "gpt-5-", "o3",     // gpt-5 family and o3 shut down 2026-12-11; 4o/4.1 on 2027-01-14
        "claude-3", "claude-opus-4", "claude-sonnet-4", "claude-haiku-4", // superseded by the 5.5 family
    ]
    static let exact: Set<String> = ["gpt-5"]

    public static func isRetired(_ model: String) -> Bool {
        let id = model.lowercased()
        return exact.contains(id) || prefixes.contains { id.hasPrefix($0) }
    }

    /// `saved` unless it is retired (or empty), in which case `fallback`.
    public static func current(_ saved: String?, fallback: String) -> String {
        guard let saved, !saved.isEmpty, !isRetired(saved) else { return fallback }
        return saved
    }
}
