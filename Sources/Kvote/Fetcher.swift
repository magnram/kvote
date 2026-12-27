// Runs the `codexbar` CLI once per account and turns its JSON into quota windows.

import Foundation

enum Fetcher {
    static let installCommand = "brew install --cask codexbar"

    /// The one the user installed goes first: it gets updates. The downloadable app also has its own (see release.sh).
    /// Looked up each time, so that Kvote finds it as soon as it is installed.
    static var codexbarPath: String? {
        let own = ProcessInfo.processInfo.environment["KVOTE_CODEXBAR"].map { [$0] }
        return (own ?? ["/opt/homebrew/bin/codexbar", "/usr/local/bin/codexbar",
                       Bundle.main.bundlePath + "/Contents/Helpers/CodexBarCLI"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func fetch(_ a: AccountConfig) async -> FetchResult {
        var dir: String?
        if let d = a.configDir {
            let full = Paths.expand(d)
            if !FileManager.default.fileExists(atPath: full) {
                return .notSetUp(T("Not set up yet. Run this in Terminal and log in: %@", "CLAUDE_CONFIG_DIR=\"\(full)\" claude"))
            }
            dir = full
        }
        var codexHome: String?
        if let h = a.codexHome {
            let full = Paths.expand(h)
            if !FileManager.default.fileExists(atPath: full + "/auth.json") {
                return .notSetUp(T("Not set up yet. Run this in Terminal and log in: %@", "CODEX_HOME=\"\(full)\" codex login"))
            }
            codexHome = full
        }
        guard let bin = codexbarPath else {
            return .failure(T("CodexBar is missing. Install it with: %@", installCommand))
        }
        var args = ["usage", "--provider", a.provider, "--json", "--no-color"]
        if let s = a.source { args += ["--source", s] }

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(Paths.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        if let dir { env["CLAUDE_CONFIG_DIR"] = dir }
        env.removeValue(forKey: "CODEX_HOME")
        if let codexHome { env["CODEX_HOME"] = codexHome }

        let (status, out, err) = await run(bin, args, env)
        if let r = parse(out, provider: a.provider) {
            if case let .ok(windows, _, _, _) = r, windows.isEmpty {
                return .failure(T("The answer had no quota data. Trying again in 10 minutes."))
            }
            return r
        }
        return .failure(errorLine(err) ?? T("Unknown error (code %ld)", Int(status)))
    }

    /// Always answers: a command that does not stop in time, or a child of it that keeps the output open, gives an error.
    static func run(_ bin: String, _ args: [String], _ env: [String: String], timeout: Double = 150) async -> (Int32, Data, String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = args
            p.environment = env
            p.currentDirectoryURL = URL(fileURLWithPath: Paths.home)
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice

            let lock = NSLock()
            var answered = false
            func answer(_ r: (Int32, Data, String)) {
                lock.lock()
                defer { lock.unlock() }
                guard !answered else { return }
                answered = true
                cont.resume(returning: r)
            }

            let done = DispatchGroup()
            let outText = Collector(out.fileHandleForReading, done), errText = Collector(err.fileHandleForReading, done)
            do { try p.run() } catch {
                outText.stop()
                errText.stop()
                return answer((-1, Data(), error.localizedDescription))
            }
            done.notify(queue: .global()) {
                p.waitUntilExit()
                answer((p.terminationStatus, outText.data, String(decoding: errText.data, as: UTF8.self)))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 5) {
                answer((-1, Data(), T("CodexBar did not answer in time.")))
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                outText.stop()
                errText.stop()
            }
        }
    }

    /// Reads a pipe without holding a thread, so that a pipe that never closes costs nothing after `stop`.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock(), handle: FileHandle, group: DispatchGroup
        private var bytes = Data(), open = true
        var data: Data { lock.withLock { bytes } }

        init(_ handle: FileHandle, _ group: DispatchGroup) {
            (self.handle, self.group) = (handle, group)
            group.enter()
            handle.readabilityHandler = { [weak self] h in
                let new = h.availableData
                if new.isEmpty { self?.stop() } else { self?.lock.withLock { self?.bytes.append(new) } }
            }
        }

        func stop() {
            guard lock.withLock({ defer { open = false }; return open }) else { return }
            handle.readabilityHandler = nil
            group.leave()
        }
    }

    static func errorLine(_ s: String) -> String? {
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = lines.last { $0.hasPrefix("Error:") } ?? lines.last
        return line.map { String($0.prefix(220)) }
    }

    static func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }

    static func date(_ x: Any?) -> Date? {
        guard let s = x as? String else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// Labels are saved in the history, so they are always English here. `Fmt.label` translates them.
    static func span(_ minutes: Int?) -> String {
        switch minutes {
        case 300: return "5 hours"
        case 10080: return "week"
        case let m? where m >= 1440: return "\(m / 1440) d"
        case let m?: return "\(m / 60) h"
        default: return ""
        }
    }

    static func window(_ w: [String: Any], title: String?) -> QuotaWindow? {
        guard let used = num(w["usedPercent"]) else { return nil }
        let minutes = num(w["windowMinutes"]).map { Int($0) }
        let s = span(minutes)
        let label: String
        if title == "Monthly Plan" {
            label = "Month"
        } else if let t = title, !["Session", "Weekly"].contains(t) {
            let clean = t.replacingOccurrences(of: " Models", with: "")
                .replacingOccurrences(of: " and ", with: "/")
                .replacingOccurrences(of: " only", with: "")
            label = s.isEmpty ? clean : "\(clean) · \(s)"
        } else {
            label = s.isEmpty ? (title ?? "Quota") : s.prefix(1).uppercased() + s.dropFirst()
        }
        return QuotaWindow(label: label, usedPercent: used, resetsAt: date(w["resetsAt"]), windowMinutes: minutes)
    }

    static func parse(_ data: Data, provider: String) -> FetchResult? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let item = arr.first(where: { $0["usage"] is [String: Any] }),
              let usage = item["usage"] as? [String: Any]
        else { return nil }
        let labels = item["rateWindowLabels"] as? [String: String] ?? [:]
        var windows: [QuotaWindow] = []
        for key in ["primary", "secondary", "tertiary"] {
            if let w = usage[key] as? [String: Any], let win = window(w, title: labels[key]) {
                windows.append(win)
            }
        }
        // Claude: model-scoped weekly limits. Mistral: the Vibe plan pool.
        if provider == "claude" || provider == "mistral", let extras = usage["extraRateWindows"] as? [[String: Any]] {
            for e in extras where (e["usageKnown"] as? Bool) != false {
                if let w = e["window"] as? [String: Any], let win = window(w, title: e["title"] as? String) {
                    windows.append(win)
                }
            }
        }
        // Antigravity: Gemini and Claude/GPT are separate pools, each with a 5-hour and a weekly limit. primary/secondary
        // hold only the tightest pool for each length, so the full list replaces them.
        if provider == "antigravity", let extras = usage["extraRateWindows"] as? [[String: Any]] {
            let all: [QuotaWindow] = extras.compactMap { e in
                guard (e["usageKnown"] as? Bool) != false, let w = e["window"] as? [String: Any] else { return nil }
                let pool = (e["title"] as? String)?.replacingOccurrences(of: " 5-hour", with: "")
                    .replacingOccurrences(of: " weekly", with: "")
                return window(w, title: pool)
            }
            if !all.isEmpty {
                windows = all.filter { $0.label.hasPrefix("Gemini") } + all.filter { !$0.label.hasPrefix("Gemini") }
            }
        }
        // Codex: monthly credit pool.
        if provider == "codex", let c = usage["providerCost"] as? [String: Any],
           let limit = num(c["limit"]), limit > 0, let used = num(c["used"]) {
            windows.append(QuotaWindow(label: "Credits · month", usedPercent: used / limit * 100,
                                       resetsAt: date(c["resetsAt"]), windowMinutes: 43200))
        }
        // Codex: saved resets. Any that the list leaves out are counted without an expiry.
        var resets: [SavedReset] = []
        if provider == "codex", let c = usage["codexResetCredits"] as? [String: Any] {
            resets = (c["credits"] as? [[String: Any]] ?? [])
                .filter { ($0["status"] as? String ?? "available") == "available" }
                .map { SavedReset(account: "", expires: date($0["expiresAt"]), source: .provider) }
            let count = Int(num(c["availableCount"]) ?? 0)
            while resets.count < count { resets.append(SavedReset(account: "", source: .provider)) }
        }
        let identity = usage["identity"] as? [String: Any]
        let email = usage["accountEmail"] as? String ?? identity?["accountEmail"] as? String
        var plan = usage["loginMethod"] as? String
        if plan?.contains("_") == true { plan = nil }
        return .ok(windows: windows, resets: resets, email: email, plan: plan)
    }
}
