import Foundation

struct AccountConfig: Codable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var short: String
    var provider: String        // claude | codex | antigravity (any codexbar provider id)
    var source: String?         // codexbar --source value; nil = provider default
    var configDir: String?      // CLAUDE_CONFIG_DIR for Claude profiles; "~" allowed
    var codexHome: String?      // CODEX_HOME for Codex profiles; "~" allowed
    var title: String?          // shown name; `name` is the key for saved state and history
    var email: String?          // the account that should be logged in here
    var muted: Bool?            // listed, but never in the menu bar or in a notification

    var display: String { title ?? name }
}

struct QuotaWindow: Codable, Hashable {
    var label: String
    var usedPercent: Double
    var resetsAt: Date?
    var windowMinutes: Int?

    var remaining: Double { max(0, min(100, 100 - usedPercent)) }
    func hasReset(_ now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

struct AccountState: Codable {
    var windows: [QuotaWindow] = []
    var resets: [SavedReset]?   // saved resets the provider reports itself
    var expected: AnnouncedReset?   // announced to everyone; only when the user turned that on
    var email: String?
    var plan: String?
    var updatedAt: Date?        // last successful fetch
    var error: String?

    /// Assumed size of a full quota, as a share of the weekly quota it draws from.
    static let sessionShareOfWeek = 0.15
    static let fableShareOfWeek = 0.5

    /// Older numbers are still listed, but not used in the menu bar or in notifications.
    func isFresh(_ now: Date) -> Bool { updatedAt.map { now.timeIntervalSince($0) < 3 * 3600 } ?? false }

    /// Percent left. An account below this is listed as empty.
    static let emptyBelow = 1.0

    static func left(_ w: QuotaWindow, _ now: Date) -> Double { w.hasReset(now) ? 100 : w.remaining }

    /// The windows that apply to every model on the account.
    func general(_ now: Date) -> [QuotaWindow] {
        let all = windows.filter { !$0.label.contains(" · ") }
        return all.isEmpty ? visibleWindows(now) : all
    }

    /// The window that decides when an empty account can be used again; nil when it has quota left.
    /// An empty 5-hour window does not count: it is back the same day.
    func emptyWindow(_ now: Date) -> QuotaWindow? {
        let long = general(now).filter { $0.windowMinutes != 300 }
        let empty = long.filter { Self.left($0, now) < Self.emptyBelow }
        guard !empty.isEmpty, windows.contains(where: { !$0.label.contains(" · ") }) || empty.count == windows.count
        else { return nil }
        return empty.max { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
    }

    /// Drops a 5-hour or Fable window when the weekly quota it draws from has less left than it does.
    func visibleWindows(_ now: Date) -> [QuotaWindow] {
        func left(_ w: QuotaWindow) -> Double { w.hasReset(now) ? 100 : w.remaining }
        func models(_ w: QuotaWindow) -> String {
            w.label.contains(" · ") ? w.label.components(separatedBy: " · ")[0] : ""
        }
        return windows.filter { w in
            let share: Double, weekModels: String
            if w.windowMinutes == 300 {
                (share, weekModels) = (Self.sessionShareOfWeek, models(w))
            } else if w.windowMinutes == 10080, models(w) == "Fable" {
                (share, weekModels) = (Self.fableShareOfWeek, "")
            } else {
                return true
            }
            guard let week = windows.first(where: { $0.windowMinutes == 10080 && models($0) == weekModels })
            else { return true }
            return left(week) >= left(w) * share
        }
    }
}

enum FetchResult {
    case ok(windows: [QuotaWindow], resets: [SavedReset], email: String?, plan: String?)
    case notSetUp(String)       // no login on this Mac
    case failure(String)
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// The two folders can be moved, so that a test copy leaves the real data alone.
    private static let env = ProcessInfo.processInfo.environment
    static let configDir = env["KVOTE_CONFIG_DIR"] ?? home + "/.config/kvote"
    static let config = configDir + "/accounts.json"
    static let stateDir = env["KVOTE_DATA_DIR"] ?? home + "/Library/Application Support/Kvote"
    static let state = stateDir + "/state.json"

    static func expand(_ p: String) -> String {
        p.hasPrefix("~") ? home + p.dropFirst() : p
    }
}
