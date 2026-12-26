import AppKit
import SwiftUI

/// Label, bar, percent and time to the reset: the right-hand columns, the same on every row.
struct WindowCells: View {
    let w: QuotaWindow
    let now: Date

    var body: some View {
        let reset = w.hasReset(now)
        let rem = reset ? 100 : w.remaining
        let color: Color = rem <= 0 ? .red : rem < 20 ? .orange : .green
        HStack(spacing: 6) {
            Text(Fmt.label(w.label)).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 112, alignment: .leading).lineLimit(1)
            ProgressView(value: rem, total: 100).tint(color).frame(width: 56)
            Text(T("%ld%% left", Int(rem))).frame(width: 72, alignment: .trailing)
            Group {
                if reset {
                    Text(T("reset"))
                } else if let r = w.resetsAt {
                    Text(Fmt.countdown(r, now)).help(T("Resets %@", Fmt.absolute(r)))
                } else {
                    Text("–")
                }
            }
            .foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
        }
        .monospacedDigit().font(.system(size: 12)).lineLimit(1)
    }
}

struct AccountName: View {
    let account: AccountConfig
    let email: String?

    var body: some View {
        HStack(spacing: 6) {
            ProviderIcon(provider: account.provider)
            Text(account.display).lineLimit(1)
        }
        .help([account.name, email].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct AccountView: View {
    let account: AccountConfig
    let state: AccountState?
    let wrongLogin: String?
    let loading: Bool
    let now: Date

    /// Longest window first, the 5-hour window last.
    var windows: [QuotaWindow] {
        let all = state?.visibleWindows(now) ?? []
        return all.filter { $0.windowMinutes != 300 } + all.filter { $0.windowMinutes == 300 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AccountName(account: account, email: state?.email).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if let w = windows.first {
                    WindowCells(w: w, now: now)
                } else if loading, state?.error == nil {
                    Text(T("Loading…")).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(windows.dropFirst(), id: \.self) { w in
                HStack { Spacer(minLength: 0); WindowCells(w: w, now: now) }
            }
            if let wrongLogin {
                Label(T("Wrong account logged in: %@. Expected %@.", wrongLogin, account.email ?? "") + " " + (state?.staleNote ?? ""),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let err = state?.error {
                Text((state?.staleNote ?? "") + err)
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

}

extension AccountState {
    /// Goes before an error, when the numbers shown are from before it.
    var staleNote: String {
        guard let u = updatedAt, !windows.isEmpty else { return "" }
        return T("Last reading %@.", Fmt.absolute(u)) + " "
    }
}

struct EmptyAccountRow: View {
    let account: AccountConfig
    let state: AccountState?
    let window: QuotaWindow
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AccountName(account: account, email: state?.email).opacity(0.7)
                Spacer()
                if let r = window.resetsAt {
                    Text(T("%ld%%, resets in %@", Int(window.remaining), Fmt.countdown(r, now)))
                        .monospacedDigit().help(Fmt.absolute(r))
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            if let err = state?.error {
                Text((state?.staleNote ?? "") + err).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}

/// What stops the whole list from working, said once.
struct Notices: View {
    @ObservedObject var store: Store

    var body: some View {
        if store.codexbarMissing {
            notice(T("CodexBar is missing. Kvote gets its numbers from there. Install it, then refresh:")) {
                HStack {
                    Text(Fetcher.installCommand).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Button(T("Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Fetcher.installCommand, forType: .string)
                    }
                    .controlSize(.small)
                }
            }
        }
        if store.resetsUnreadable {
            notice(T("resets.json has an error, so saved resets cannot be changed.")) {
                Button(T("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: SavedReset.path)])
                }
                .controlSize(.small)
            }
        }
        if let error = store.configError {
            notice(error) {
                Button(T("Edit accounts…")) { store.editAccounts() }.controlSize(.small)
            }
        } else if store.accounts.isEmpty {
            notice(T("No accounts yet. Log in with Claude Code or Codex, then refresh, or add accounts yourself.")) {
                Button(T("Edit accounts…")) { store.editAccounts() }.controlSize(.small)
            }
        }
    }

    func notice<C: View>(_ text: String, @ViewBuilder _ action: () -> C) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 6) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                action()
            }
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.system(size: 12))
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AccountList: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let header = store.extras?.listHeader(store) { header }
            OfferLines(store: store)
            ForEach(store.active) { a in
                VStack(alignment: .leading, spacing: 4) {
                    AccountView(account: a, state: store.states[a.name], wrongLogin: store.wrongLogin(a),
                                loading: store.isRefreshing, now: store.now)
                    AnnouncedLine(store: store, account: a)
                    ResetLine(store: store, account: a)
                }
            }
            if !store.empty.isEmpty {
                Divider()
                Text(T("Empty")).font(.caption).foregroundStyle(.secondary)
                ForEach(store.empty) { a in
                    if let w = store.emptyWindow(a) {
                        VStack(alignment: .leading, spacing: 4) {
                            EmptyAccountRow(account: a, state: store.states[a.name], window: w, now: store.now)
                            AnnouncedLine(store: store, account: a)
                            ResetLine(store: store, account: a)
                        }
                    }
                }
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(T("AI quotas")).font(.headline)
                if let t = store.lastRefresh {
                    Text(T("Updated %@", Fmt.absolute(t))).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.isRefreshing { ProgressView().controlSize(.small) }
                Button { HistoryWindow.show(store) } label: { Image(systemName: "chart.xyaxis.line") }
                    .buttonStyle(.borderless).help(T("History"))
                Button { store.refresh(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help(T("Refresh now"))
                    .disabled(store.isRefreshing)
                Menu {
                    Toggle(T("Launch at login"), isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    Toggle(T("Get announced resets from the web"), isOn: Binding(
                        get: { store.announcementsOn },
                        set: { store.setAnnouncements($0) }
                    ))
                    .help(T("Reads codex-reset.com and claude-reset.com. They see your IP address, but nothing about your accounts."))
                    Button(T("Saved resets…")) { ResetWindow.show(store) }
                    if !store.unlisted.isEmpty {
                        Button(T("Add from this Mac: %@", store.unlisted.map(\.name).joined(separator: ", "))) { store.addUnlisted() }
                    }
                    Button(T("Edit accounts…")) {
                        store.editAccounts()
                    }
                    Divider()
                    Button(T("Quit Kvote")) { NSApp.terminate(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            Notices(store: store)
            AccountList(store: store)
        }
        .padding(14)
        .frame(width: 545)
    }
}
