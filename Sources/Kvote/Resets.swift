// Saved limit resets: a reset the subscription lets you take when you want, usually with an expiry.
// Codex reports its own. Claude does not, so those are typed in here.

import AppKit
import SwiftUI

struct SavedReset: Codable, Identifiable, Hashable {
    enum Source: String, Codable { case manual, provider }
    /// full: every quota on the account. fable: the Fable week, the part of the week spent on Fable, and the 5-hour window.
    /// Neither moves the day the week resets. https://support.claude.com/en/articles/17007452-what-is-a-limit-reset
    enum Kind: String, Codable, CaseIterable {
        case full, fable
        func title(_ n: Int) -> String {
            switch self {
            case .full: return T(n == 1 ? "full reset" : "full resets")
            case .fable: return T(n == 1 ? "Fable reset" : "Fable resets")
            }
        }
    }
    var id = UUID()
    var account: String         // AccountConfig.name
    var expires: Date?
    var source: Source = .manual
    var kind: Kind = .full

    /// Sources round the expiry differently, so an hour apart still counts as the same reset.
    func same(_ o: SavedReset) -> Bool {
        guard account == o.account, kind == o.kind else { return false }
        guard let a = expires, let b = o.expires else { return expires == o.expires }
        return abs(a.timeIntervalSince(b)) < 3600
    }

    static let path = Paths.configDir + "/resets.json"

    /// An empty list when there is no file. Throws when there is one that cannot be read.
    static func load(_ path: String = path) throws -> [SavedReset] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode([SavedReset].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    static func save(_ list: [SavedReset], _ path: String = path) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try enc.encode(list).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// The saved reset that was taken between two readings of the same week; nil when none was.
    static func taken(old: [QuotaWindow], new: [QuotaWindow]) -> Kind? {
        func drop(_ fable: Bool) -> (Double, Double)? {
            func pick(_ l: [QuotaWindow]) -> QuotaWindow? {
                l.first { $0.windowMinutes == 10080 && (fable ? $0.label.hasPrefix("Fable") : !$0.label.contains(" · ")) }
            }
            guard let o = pick(old), let n = pick(new), let a = o.resetsAt, let b = n.resetsAt,
                  abs(a.timeIntervalSince(b)) < 600 else { return nil }
            return (o.usedPercent, n.usedPercent)
        }
        guard let week = drop(false) else { return nil }
        let fable = drop(true)
        let onFable = (fable?.0 ?? 0) * AccountState.fableShareOfWeek
        if week.0 - onFable >= 8, week.1 <= 5 { return .full }
        if let fable, fable.0 >= 10, fable.1 <= 3 { return .fable }
        return nil
    }
}

extension Store {
    /// Unexpired resets, the first to expire first.
    func resets(_ a: AccountConfig) -> [SavedReset] {
        guard wrongLogin(a) == nil else { return [] }
        return (typedResets.filter { $0.account == a.name } + (states[a.name]?.resets ?? []))
            .filter { $0.expires.map { $0 > now } ?? true }
            .sorted { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) }
    }

    /// Percent of the week a Fable reset gives back now; nil when the Fable reading is missing.
    func fableGain(_ a: AccountConfig) -> Double? {
        let long = (states[a.name]?.windows ?? []).filter { $0.windowMinutes == 10080 }
        guard let fable = long.first(where: { $0.label.hasPrefix("Fable") }), !fable.hasReset(now),
              let week = long.first(where: { !$0.label.contains(" · ") }), !week.hasReset(now) else { return nil }
        return min(week.usedPercent, fable.usedPercent * AccountState.fableShareOfWeek)
    }

    func loadResets() {
        do {
            typedResets = try SavedReset.load()
            resetsUnreadable = false
        } catch {
            resetsUnreadable = true
        }
    }

    func addReset(_ account: String, _ expires: Date?, _ kind: SavedReset.Kind) {
        addResets([account], expires, kind)
    }

    /// Adds the same reset to several accounts. False when it was not saved.
    @discardableResult func addResets(_ accounts: [String], _ expires: Date?, _ kind: SavedReset.Kind) -> Bool {
        changeResets { $0 += accounts.map { .init(account: $0, expires: expires, kind: kind) } }
    }

    @discardableResult func remove(_ r: SavedReset) -> Bool {
        changeResets { $0.removeAll { $0.id == r.id } }
    }

    /// The change counts only when it is saved. A file that cannot be read is left alone.
    @discardableResult private func changeResets(_ change: (inout [SavedReset]) -> Void) -> Bool {
        loadResets()
        guard !resetsUnreadable else { return false }
        var list = typedResets
        change(&list)
        list.removeAll { $0.expires.map { $0 < Date() } ?? false }
        do { try SavedReset.save(list) } catch { return false }
        typedResets = list
        extras?.resetsChanged(self)
        return true
    }

    /// Takes a used reset off the list when the reading shows that its quota came back in the middle of the week.
    func noticeTaken(_ a: AccountConfig, old: [QuotaWindow], new: [QuotaWindow]) {
        guard let kind = SavedReset.taken(old: old, new: new),
              let r = resets(a).first(where: { $0.kind == kind && $0.source == .manual }) else { return }
        guard remove(r), !muted(a) else { return }
        Notifier.shared.post([.init(
            key: r.id.uuidString, title: T("%@: %@ used", a.short, kind.title(1)),
            body: T("The quota came back in the middle of the week, so Kvote took the reset off the list. Add it again if that is wrong."))])
    }
}

struct ResetLine: View {
    @ObservedObject var store: Store
    let account: AccountConfig

    var body: some View {
        let all = store.resets(account)
        ForEach(SavedReset.Kind.allCases, id: \.self) { kind in line(kind, all.filter { $0.kind == kind }) }
    }

    /// In steps, because older compilers give up on one long expression.
    private func text(_ kind: SavedReset.Kind, _ list: [SavedReset], _ first: SavedReset) -> String {
        var s = "\(list.count) \(kind.title(list.count))"
        if let e = first.expires {
            let same = list.allSatisfy { $0.same(first) }
            s += T(same ? ", expires in %@" : ", the first expires in %@", Fmt.countdown(e, store.now))
        }
        if kind == .fable, let gain = store.fableGain(account), gain >= 1 {
            s += T(", gives back about %ld%% of the week now", Int(gain))
        }
        return s
    }

    @ViewBuilder func line(_ kind: SavedReset.Kind, _ list: [SavedReset]) -> some View {
        if let first = list.first {
            let soon = first.expires.map { $0.timeIntervalSince(store.now) < 24 * 3600 } ?? false
            Button { ResetWindow.show(store) } label: {
                Label {
                    Text(text(kind, list, first))
                } icon: { Image(systemName: "arrow.counterclockwise.circle.fill") }
                    .font(.caption).foregroundStyle(soon ? Color.orange : Color.secondary)
            }
            .buttonStyle(.plain).padding(.leading, 22)
            .help(list.map { $0.expires.map { T("Expires %@", Fmt.absolute($0)) } ?? T("No known expiry") }.joined(separator: "\n"))
        }
    }
}

struct ResetsView: View {
    @ObservedObject var store: Store
    @State private var account = ""
    @State private var kind = SavedReset.Kind.full
    @State private var hasExpiry = true
    @State private var expires = Calendar.current.date(byAdding: .day, value: 7, to: Date())!

    /// Codex reports its own resets, so only the other accounts can be typed in.
    var choices: [AccountConfig] { store.accounts.filter { $0.provider != "codex" } }

    var isClaude: Bool { store.accounts.first { $0.name == account }?.provider == "claude" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let rows = store.accounts.flatMap { a in store.resets(a).map { (a, $0) } }
            if rows.isEmpty { Text(T("No saved resets")).foregroundStyle(.secondary) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let (a, r) = row
                HStack(spacing: 8) {
                    AccountName(account: a, email: a.email)
                    Text(r.kind.title(1) + ", " + (r.expires.map { T("expires %@", Fmt.absolute($0)) } ?? T("no known expiry"))).foregroundStyle(.secondary)
                    Spacer()
                    if r.source == .provider {
                        Text(T("From Codex")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button(T("Remove")) { store.remove(r) }.help(T("When it is used or was added by mistake"))
                    }
                }
            }
            if let footer = store.extras?.resetsFooter(store) { footer }
            Divider()
            Text(T("Add")).font(.headline)
            Picker(T("Account"), selection: $account) {
                ForEach(choices) { Text($0.display).tag($0.name) }
            }
            .frame(maxWidth: 300)
            if isClaude {
                Picker(T("Type"), selection: $kind) {
                    Text(T("Full")).tag(SavedReset.Kind.full)
                    Text(T("Fable only")).tag(SavedReset.Kind.fable)
                }
                .pickerStyle(.segmented).fixedSize()
            }
            HStack {
                Toggle(T("Expires"), isOn: $hasExpiry)
                DatePicker("", selection: $expires, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().disabled(!hasExpiry)
                Spacer()
                Button(T("Add")) { store.addReset(account, hasExpiry ? expires : nil, isClaude ? kind : .full) }
                    .keyboardShortcut(.defaultAction).disabled(account.isEmpty || store.resetsUnreadable)
            }
            if isClaude {
                Text(kind == .full ? T("Full: refills the week, Fable and the 5-hour quota.")
                    : T("Fable only: refills Fable and the 5-hour quota, and gives back the part of the week that was spent on Fable."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(T("Kvote reads the ones from Codex. Claude does not report saved resets, so add those here."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.locale, Fmt.locale)
        .padding(16).frame(width: 620)
        .onAppear { if account.isEmpty { account = choices.first { $0.provider == "claude" }?.name ?? choices.first?.name ?? "" } }
    }
}

@MainActor
enum ResetWindow {
    private static var window: NSWindow?

    static func show(_ store: Store) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ResetsView(store: store)))
            w.styleMask = [.titled, .closable]
            w.title = T("Saved resets")
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
