import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [AccountConfig] = []
    @Published var states: [String: AccountState] = [:]
    @Published var isRefreshing = false
    @Published var configError: String?
    @Published var resetsUnreadable = false
    @Published var unlisted: [AccountConfig] = []       // logins on this Mac that are not in accounts.json
    @Published var codexbarMissing = false
    @Published var typedResets: [SavedReset] = []
    @Published var announcementsOn = UserDefaults.standard.bool(forKey: Store.announcementsKey)
    @Published var offers: [ResetOffer] = []
    var offersNextAt = Date.distantPast
    let extras = makeExtras()
    private let history = HistoryLog()
    @Published var lastRefresh: Date?
    @Published var now = Date()
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var timers: [Timer] = []
    let refreshInterval: TimeInterval = 10 * 60

    init() {
        loadConfig()
        loadState()
        loadResets()
        timers.append(Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        })
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    /// Without a file, the list starts with the logins found on this Mac.
    func loadConfig() {
        if case .missing = AccountFile.read(Paths.config) {
            let found = AccountFinder.unlisted(AccountFinder.logins(home: Paths.home), in: [], home: Paths.home)
            if !found.isEmpty { try? AccountFile.add(found, to: Paths.config) }
        }
        switch AccountFile.read(Paths.config) {
        case .missing: (accounts, configError) = ([], nil)
        case let .invalid(message): configError = message       // keep the accounts from before the bad edit
        case let .accounts(list): (accounts, configError) = (list, nil)
        }
        unlisted = configError != nil ? []
            : AccountFinder.unlisted(AccountFinder.logins(home: Paths.home), in: accounts, home: Paths.home)
    }

    func addUnlisted() {
        try? AccountFile.add(unlisted, to: Paths.config)
        loadConfig()
        refresh(manual: true)
    }

    func editAccounts() {
        if case .missing = AccountFile.read(Paths.config) { try? AccountFile.add([], to: Paths.config) }
        NSWorkspace.shared.open(URL(fileURLWithPath: Paths.config))
    }

    func loadState() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = FileManager.default.contents(atPath: Paths.state),
           let s = try? dec.decode([String: AccountState].self, from: data) {
            states = s
        }
    }

    func saveState() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(atPath: Paths.stateDir, withIntermediateDirectories: true)
        // An error can quote what another program printed, so it stays out of the file.
        let clean = states.mapValues { s in var s = s; s.error = nil; return s }
        if let data = try? enc.encode(clean) {
            FileManager.default.createFile(atPath: Paths.state, contents: data)
        }
    }

    /// The email that is logged in when it is not the one the account should have.
    func wrongLogin(_ a: AccountConfig) -> String? {
        guard let want = a.email, let got = states[a.name]?.email, !got.isEmpty,
              want.lowercased() != got.lowercased() else { return nil }
        return got
    }

    var active: [AccountConfig] { accounts.filter { emptyWindow($0) == nil } }
    var empty: [AccountConfig] { accounts.filter { emptyWindow($0) != nil } }

    func emptyWindow(_ a: AccountConfig) -> QuotaWindow? {
        wrongLogin(a) == nil ? states[a.name]?.emptyWindow(now) : nil
    }

    func refresh(manual: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true
        loadConfig()
        loadResets()
        codexbarMissing = Fetcher.codexbarPath == nil
        let list = codexbarMissing ? [] : accounts
        extras?.willRefresh(self, manual: manual)
        Task {
            await withTaskGroup(of: (String, FetchResult).self) { group in
                for a in list {
                    group.addTask { (a.name, await Fetcher.fetch(a)) }
                }
                for await (name, result) in group {
                    self.apply(name, result)
                }
            }
            await self.refreshAnnouncements()
            self.isRefreshing = false
            if !self.codexbarMissing { self.lastRefresh = Date() }
            self.now = Date()
            self.saveState()
            self.extras?.didRefresh(self)
            self.notifyExpiringQuota()
        }
    }

    func apply(_ name: String, _ r: FetchResult) {
        var s = states[name] ?? AccountState()
        switch r {
        case let .ok(windows, resets, email, plan):
            let before = s.windows
            s.email = email
            s.error = nil
            states[name] = s
            // Another login's numbers must not replace this account's, or be compared with them.
            guard let a = accounts.first(where: { $0.name == name }), wrongLogin(a) == nil else { return }
            s.windows = windows
            let tookOwn = (s.resets?.count ?? 0) > resets.count
            s.resets = resets
            s.plan = plan
            s.updatedAt = Date()
            // A saved reset fills the week too, but the announced one still comes.
            if !tookOwn, a.email == nil || email != nil { s.noticeLanded(before: before, Date()) }
            states[name] = s
            history.record(account: name, windows: windows, at: Date())
            if a.email == nil || email != nil { noticeTaken(a, old: before, new: windows) }
        case let .notSetUp(msg):
            // Without a login the old windows may belong to another account.
            s = AccountState()
            s.error = msg
        case let .failure(msg):
            s.error = msg
        }
        states[name] = s
    }

    func muted(_ a: AccountConfig) -> Bool { a.muted == true || extras?.mutes(a) == true }

    /// The quota most at risk of being wasted: leftover quota with the soonest reset (within 24 h).
    var headline: String {
        var best: (Date, String)?
        for a in accounts where !muted(a) && wrongLogin(a) == nil {
            guard let s = states[a.name], s.isFresh(now) else { continue }
            for w in s.visibleWindows(now) {
                guard let r = s.nextReset(w, now), r > now, r.timeIntervalSince(now) <= 24 * 3600,
                      w.remaining >= 15 else { continue }
                if best == nil || r < best!.0 {
                    best = (r, "\(a.short) \(Int(w.remaining))% · \(Fmt.countdown(r, now))")
                }
            }
        }
        return best?.1 ?? ""
    }

    /// Notify once per window when a weekly-or-longer quota still has ≥ 20 % left and resets within 12 h,
    /// and once per saved reset that expires within 24 h.
    func notifyExpiringQuota() {
        let now = Date()
        var notices: [Notice] = []
        for a in accounts where !muted(a) && wrongLogin(a) == nil {
            for r in resets(a) {
                guard let e = r.expires, e.timeIntervalSince(now) <= 24 * 3600 else { continue }
                notices.append(.init(key: "\(a.name)|reset|\(r.kind.rawValue)|\(Int(e.timeIntervalSince1970 / 3600))",
                                     title: T("%@: a %@ expires soon", a.short, r.kind.title(1)),
                                     body: T("It expires %@ (in %@).", Fmt.absolute(e), Fmt.countdown(e, now))))
            }
            guard let s = states[a.name], s.isFresh(now) else { continue }
            for w in s.visibleWindows(now) {
                guard (w.windowMinutes ?? 0) >= 1440, let r = s.nextReset(w, now), r > now,
                      r.timeIntervalSince(now) <= 12 * 3600, w.remaining >= 20 else { continue }
                let announced = r == w.resetsAt ? nil : s.expected
                notices.append(.init(key: "\(a.name)|\(w.label)|\(announced?.url ?? String(Int(r.timeIntervalSince1970)))",
                                     title: T("%@: %ld%% quota left", a.short, Int(w.remaining)),
                                     body: announced != nil
                                         ? T("OpenAI has announced a reset by %@ (in %@).", Fmt.absolute(r), Fmt.countdown(r, now))
                                             + " " + T("Data from %@", "codex-reset.com")
                                         : T("%@ resets %@ (in %@).", Fmt.label(w.label), Fmt.absolute(r), Fmt.countdown(r, now))))
            }
        }
        Notifier.shared.post(notices)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Kvote: login item change failed: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
