// Resets that OpenAI and Anthropic announce to everyone. Off until the user turns it on, since it is the only thing
// Kvote reads from the web itself. Both sources are independent projects that ask for a visible credit:
//   Codex: codex-reset.com. Only a post with a stated time counts; the site's probabilities are not used.
//   Claude: claude-reset.com (CC BY 4.0). New saved resets, which Claude does not report itself.

import AppKit
import SwiftUI

/// A reset of every Codex account by a stated time.
struct AnnouncedReset: Codable, Hashable {
    var at: Date
    var announced: Date
    var url: String             // the post
    var landed = false

    /// Announced resets are sometimes hours late.
    static let grace: TimeInterval = 12 * 3600
    /// A reset this long before the stated time counts as the announced one. An earlier one is another reset: the next
    /// can be announced while the one before is still reaching accounts.
    static let early: TimeInterval = 6 * 3600

    func inGrace(_ now: Date) -> Bool { now < at.addingTimeInterval(Self.grace) }
    func isOpen(_ now: Date) -> Bool { !landed && inGrace(now) }

    func covers(_ reset: Date) -> Bool {
        reset >= max(announced, at.addingTimeInterval(-Self.early)) && reset < at.addingTimeInterval(Self.grace)
    }

    enum Answer: Equatable {
        case nothing            // no announced reset now
        case announced(AnnouncedReset)
    }

    /// nil when the data is not the forecast. Fields that are missing or changed give `nothing`.
    static func parse(_ data: Data, _ now: Date) -> Answer? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], j["updated_at"] is String else { return nil }
        guard let s = j["official_signal"] as? [String: Any], s["signal_type"] as? String == "dated_commitment",
              let at = Fetcher.date((s["window"] as? [String: Any])?["target_at"]), let announced = Fetcher.date(s["at"]),
              let url = s["url"] as? String, url.hasPrefix("https://x.com/"),
              announced <= now, at > announced, at.timeIntervalSince(now) < 7 * 86400 else { return .nothing }
        var r = AnnouncedReset(at: at, announced: announced, url: url)
        if let last = Fetcher.date(j["last_reset_at"]), r.covers(last) { r.landed = true }
        return r.isOpen(now) || r.landed ? .announced(r) : .nothing
    }

    /// What to keep after an answer; nil is no answer, and then the old one stays until its grace is over.
    /// One that has landed stays as long, so that it is not shown again if the source is slow to see it.
    static func merge(_ old: AnnouncedReset?, _ answer: Answer?, _ now: Date) -> AnnouncedReset? {
        switch answer {
        case .announced(var new)?:
            if let old, old.url == new.url, old.landed { new.landed = true }
            return new
        case .nothing?:
            // The source can drop the post when its time has passed, while the reset is only late.
            return old.flatMap { ($0.at <= now || $0.landed) && $0.inGrace(now) ? $0 : nil }
        case nil:
            return old.flatMap { $0.inGrace(now) ? $0 : nil }
        }
    }
}

/// A saved reset that Anthropic gives to many Claude accounts, but not always to all.
struct ResetOffer: Hashable, Identifiable {
    var id: String
    var expires: Date
    var url: String

    /// Offers that people checked and that can still be taken; nil when the data is not the list.
    static func parse(_ data: Data, _ now: Date) -> [ResetOffer]? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = j["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { o in
            guard o["reset_type"] as? String == "banked", o["verification"] as? String == "curated",
                  let id = o["id"] as? String, let e = Fetcher.date(o["usable_until"]),
                  e > now, e.timeIntervalSince(now) < 180 * 86400,
                  let url = (o["source"] as? [String: Any])?["url"] as? String,
                  ["https://x.com/", "https://support.claude.com/"].contains(where: url.hasPrefix) else { return nil }
            return ResetOffer(id: id, expires: e, url: url)
        }
    }

    /// Leaves out the ones the user answered, and the ones already typed in.
    static func unanswered(_ all: [ResetOffer], answered: [String], typed: [SavedReset]) -> [ResetOffer] {
        all.filter { o in
            !answered.contains(o.id) && !typed.contains { $0.expires.map { abs($0.timeIntervalSince(o.expires)) < 3600 } ?? false }
        }
    }
}

extension AccountState {
    /// The week was filled up before its own reset, around the time of the announced one.
    mutating func noticeLanded(before: [QuotaWindow], _ now: Date) {
        func week(_ l: [QuotaWindow]) -> QuotaWindow? { l.first { $0.windowMinutes == 10080 && !$0.label.contains(" · ") } }
        guard let e = expected, e.isOpen(now), e.covers(now), let old = week(before), let new = week(windows),
              !old.hasReset(now), old.usedPercent - new.usedPercent >= 3, new.usedPercent <= 5 else { return }
        expected?.landed = true
    }

    /// When the quota left in a window is lost: at its reset, or at an announced one before it.
    /// A 5-hour window is back the same day, and a window with its own name, such as credits, is not part of the reset.
    func nextReset(_ w: QuotaWindow, _ now: Date) -> Date? {
        guard (w.windowMinutes ?? 0) >= 1440, !w.label.contains(" · "), let e = expected, e.isOpen(now), e.at > now
        else { return w.resetsAt }
        return min(e.at, w.resetsAt ?? .distantFuture)
    }
}

enum AnnouncementSource {
    static let codex = URL(string: "https://codex-reset.com/")!
    static let claude = URL(string: "https://claude-reset.com/")!

    /// KVOTE_ANNOUNCEMENTS=<folder> reads codex.json and claude.json there instead, for a test copy.
    private static let testFolder = ProcessInfo.processInfo.environment["KVOTE_ANNOUNCEMENTS"]

    static func codexForecast() async -> Data? { await get(codex.appending(path: "api/forecast"), test: "codex.json") }
    static func claudeResets() async -> Data? { await get(claude.appending(path: "data/resets.json"), test: "claude.json") }

    private static func get(_ url: URL, test: String) async -> Data? {
        if let testFolder { return FileManager.default.contents(atPath: testFolder + "/" + test) }
        var r = URLRequest(url: url, timeoutInterval: 10)
        // Both sites ask programs to say who they are.
        r.setValue("Kvote (+https://github.com/magnram/kvote)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: r),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

extension Store {
    static let announcementsKey = "announcedResets"
    private static let answeredKey = "answeredOffers"

    private var claudeAccounts: [AccountConfig] { accounts.filter { $0.provider == "claude" } }

    /// The offers to show. One that the user types in under “Saved resets…” goes away at once.
    var openOffers: [ResetOffer] {
        ResetOffer.unanswered(offers, answered: UserDefaults.standard.stringArray(forKey: Self.answeredKey) ?? [], typed: typedResets)
            .filter { $0.expires > now }
    }

    func setAnnouncements(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.announcementsKey)
        announcementsOn = on
        offersNextAt = .distantPast
        if on {
            Task {
                await self.refreshAnnouncements()
                self.saveState()
            }
        } else {
            offers = []
            for name in states.keys { states[name]?.expected = nil }
            saveState()
        }
    }

    /// The Claude list changes a few times a year, so it is read once an hour.
    func refreshAnnouncements() async {
        guard announcementsOn else { return }
        if accounts.contains(where: { $0.provider == "codex" }) {
            let answer = await AnnouncementSource.codexForecast().flatMap { AnnouncedReset.parse($0, Date()) }
            // It can be turned off while the site answers.
            guard announcementsOn else { return }
            for a in accounts where a.provider == "codex" {
                guard let s = states[a.name] else { continue }
                states[a.name]?.expected = AnnouncedReset.merge(s.expected, answer, Date())
            }
        }
        if !claudeAccounts.isEmpty, Date() >= offersNextAt,
           let all = await AnnouncementSource.claudeResets().flatMap({ ResetOffer.parse($0, Date()) }), announcementsOn {
            offersNextAt = Date().addingTimeInterval(3600)
            offers = all
            // A muted account gives no notifications.
            guard claudeAccounts.contains(where: { !muted($0) }) else { return }
            Notifier.shared.post(openOffers.map {
                .init(key: "offer|" + $0.id, title: T("New saved reset from Anthropic"),
                      body: T("It expires %@. Open Kvote to add it to your accounts.", Fmt.absolute($0.expires))
                          + " " + T("Data from %@", "Claude Code Resets"))
            })
        }
    }

    /// Adds the offer to every Claude account, or hides it when kind is nil.
    func answer(_ o: ResetOffer, _ kind: SavedReset.Kind?) {
        if let kind, !addResets(claudeAccounts.map(\.name), o.expires, kind) { return }
        let answered = (UserDefaults.standard.stringArray(forKey: Self.answeredKey) ?? []) + [o.id]
        UserDefaults.standard.set(Array(answered.suffix(100)), forKey: Self.answeredKey)
        offers.removeAll { $0.id == o.id }
    }
}

/// «Data from <site>», which opens the site.
struct SourceCredit: View {
    let name: String
    let url: URL

    var body: some View {
        Link(T("Data from %@", name), destination: url).font(.caption).foregroundStyle(.secondary).underline()
    }
}

struct AnnouncedLine: View {
    @ObservedObject var store: Store
    let account: AccountConfig

    var body: some View {
        if store.wrongLogin(account) == nil, let e = store.states[account.name]?.expected, e.isOpen(store.now),
           let post = URL(string: e.url) {
            HStack(spacing: 8) {
                Button { NSWorkspace.shared.open(post) } label: {
                    Label(e.at > store.now ? T("Reset announced by %@", Fmt.absolute(e.at))
                        : T("Announced reset is late"), systemImage: "megaphone.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                .buttonStyle(.plain).help(T("Stated time: %@. Click to open the announcement.", Fmt.absolute(e.at)))
                SourceCredit(name: "codex-reset.com", url: AnnouncementSource.codex)
            }
            .padding(.leading, 22)
        }
    }
}

struct OfferLines: View {
    @ObservedObject var store: Store

    var body: some View {
        ForEach(store.openOffers) { o in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(T("New saved reset from Anthropic"), systemImage: "gift.fill").foregroundStyle(.orange)
                    HStack(spacing: 8) {
                        Text(T("Expires %@", Fmt.absolute(o.expires))).font(.caption).foregroundStyle(.secondary)
                        SourceCredit(name: "Claude Code Resets", url: AnnouncementSource.claude)
                    }
                    .lineLimit(1).padding(.leading, 22)
                }
                Spacer(minLength: 0)
                Menu(T("Add")) {
                    Button(T("Full, on all Claude accounts")) { store.answer(o, .full) }
                    Button(T("Fable only, on all Claude accounts")) { store.answer(o, .fable) }
                    Divider()
                    if let url = URL(string: o.url) { Button(T("Open the announcement")) { NSWorkspace.shared.open(url) } }
                    Button(T("Hide")) { store.answer(o, nil) }
                }
                .fixedSize().disabled(store.resetsUnreadable)
                .help(T("Not every account gets every reset. Remove it afterwards under “Saved resets…” where it does not apply."))
            }
            .font(.system(size: 12))
        }
    }
}
