// Quota history: one JSON line per changed reading, one file per month, and the window that shows it.

import AppKit
import Charts
import SwiftUI

struct Reading: Codable {
    var at: Int             // unix seconds
    var account: String     // AccountConfig.name
    var label: String
    var used: Double
    var resetsAt: Int?
    var minutes: Int?

    var date: Date { Date(timeIntervalSince1970: TimeInterval(at)) }
    var left: Double { max(0, min(100, 100 - used)) }
}

final class HistoryLog {
    static let dir = Paths.stateDir + "/history"
    private var last: [String: Reading] = [:]

    static func file(_ d: Date) -> String {
        let c = Calendar(identifier: .iso8601).dateComponents([.year, .month], from: d)
        return String(format: "%@/%04d-%02d.jsonl", dir, c.year!, c.month!)
    }

    /// Unchanged readings are kept once an hour, and more often for the 5-hour quota: what was unused at its reset
    /// is only known from a reading in the last 30 minutes.
    func record(account: String, windows: [QuotaWindow], at: Date) {
        let enc = JSONEncoder()
        var data = Data()
        for w in windows {
            let r = Reading(at: Int(at.timeIntervalSince1970), account: account, label: w.label, used: w.usedPercent,
                            resetsAt: w.resetsAt.map { Int($0.timeIntervalSince1970) }, minutes: w.windowMinutes)
            let key = account + "|" + w.label
            if let l = last[key], abs(l.used - r.used) < 0.5, r.at - l.at < (w.windowMinutes == 300 ? 1200 : 3600),
               abs((l.resetsAt ?? 0) - (r.resetsAt ?? 0)) < 300 { continue }
            guard let line = try? enc.encode(r) else { continue }
            last[key] = r
            data += line + Data("\n".utf8)
        }
        guard !data.isEmpty else { return }
        let fm = FileManager.default, path = Self.file(at)
        try? fm.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
        guard let h = FileHandle(forWritingAtPath: path) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
    }

    static func load(since: Date) -> [Reading] {
        let first = (file(since) as NSString).lastPathComponent
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasSuffix(".jsonl") && $0 >= first }.sorted()
        let dec = JSONDecoder(), from = Int(since.timeIntervalSince1970)
        return names.flatMap { name -> [Reading] in
            guard let data = FileManager.default.contents(atPath: dir + "/" + name) else { return [] }
            return data.split(separator: UInt8(ascii: "\n")).compactMap { try? dec.decode(Reading.self, from: $0) }
        }
        .filter { $0.at >= from }
        .sorted { $0.at < $1.at }
    }
}

struct Series: Identifiable {
    struct Unused: Identifiable { var id: Date { reset }; let reset: Date; let left: Double }

    var id: String
    var account: AccountConfig
    var label: String
    var points: [Reading]
    /// What was left at each reset that has passed. Only when the last reading was close to the reset.
    var unused: [Unused]

    static func build(_ readings: [Reading], accounts: [AccountConfig], short: Bool) -> [Series] {
        let groups = Dictionary(grouping: readings) { $0.account + "|" + $0.label }
        return accounts.flatMap { a in
            groups.values.filter { $0[0].account == a.name && ($0.last!.minutes == 300) == short }
                .sorted { $0[0].label == "Week" ? $1[0].label != "Week" : $1[0].label != "Week" && $0[0].label < $1[0].label }
                .map { rs in
                    var unused: [Unused] = []
                    let slack = short ? 1800 : 6 * 3600
                    for (p, n) in zip(rs, rs.dropFirst()) {
                        guard let r = p.resetsAt, let nr = n.resetsAt, nr - r > 3600, n.at >= r - 300,
                              r - p.at < slack || p.left < 5 else { continue }
                        unused.append(.init(reset: Date(timeIntervalSince1970: TimeInterval(r)), left: p.left))
                    }
                    return Series(id: a.name + "|" + rs[0].label, account: a, label: rs[0].label,
                                  points: thin(rs), unused: unused)
                }
        }
    }

    /// At most about 500 points per chart: the last reading in each time slot.
    static func thin(_ rs: [Reading]) -> [Reading] {
        guard rs.count > 500, let a = rs.first?.at, let b = rs.last?.at else { return rs }
        let slot = max(1, (b - a) / 500)
        return rs.enumerated().filter { i, r in
            i == 0 || i == rs.count - 1 || (rs[i + 1].at - a) / slot != (r.at - a) / slot
        }.map(\.element)
    }
}

struct SeriesChart: View {
    let series: Series
    let from: Date
    let to: Date
    @State private var hover: Date?

    /// Points with the number of their unbroken stretch: no line is drawn where readings are missing.
    var stretches: [(part: Int, reading: Reading)] {
        var part = 0, last: Int?
        return series.points.map { r in
            if let l = last, r.at - l > max(3 * 3600, Int(to.timeIntervalSince(from)) / 200) { part += 1 }
            last = r.at
            return (part, r)
        }
    }

    var hovered: Reading? {
        guard let hover else { return nil }
        return series.points.last { $0.date <= hover } ?? series.points.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProviderIcon(provider: series.account.provider)
                Text(series.account.display).font(.system(size: 13, weight: .semibold))
                Text(Fmt.label(series.label)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let r = hovered ?? series.points.last {
                    Text(T("%ld%% left", Int(r.left))).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    if hover != nil { Text(Fmt.absolute(r.date)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                }
            }
            Chart {
                ForEach(stretches, id: \.reading.at) { part, r in
                    AreaMark(x: .value("Time", r.date), y: .value("Left", r.left), series: .value("Part", part))
                        .foregroundStyle(Color.accentColor.opacity(0.1)).interpolationMethod(.stepEnd)
                    LineMark(x: .value("Time", r.date), y: .value("Left", r.left), series: .value("Part", part))
                        .foregroundStyle(Color.accentColor).interpolationMethod(.stepEnd)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if hover != nil, let r = hovered {
                    RuleMark(x: .value("Time", r.date)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", r.date), y: .value("Left", r.left))
                        .foregroundStyle(Color.accentColor).symbolSize(60)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: from...to)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { v in
                    AxisGridLine()
                    AxisValueLabel { Text(T("%ld%%", v.as(Int.self) ?? 0)) }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { v in
                    AxisTick()
                    AxisValueLabel {
                        if let d = v.as(Date.self) {
                            Text(to.timeIntervalSince(from) <= 2 * 86400 ? Fmt.timeF.string(from: d) : Fmt.shortDay.string(from: d))
                        }
                    }
                }
            }
            .chartXSelection(value: $hover)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        if case let .active(p) = phase, let frame = proxy.plotFrame {
                            hover = proxy.value(atX: p.x - geo[frame].minX)
                        } else {
                            hover = nil
                        }
                    }
                }
            }
            .frame(height: 90)
            if !series.unused.isEmpty {
                Text(T("Unused at reset:") + " " + series.unused.suffix(5).map {
                    T("%ld%%", Int($0.left)) + " (\(Fmt.shortDay.string(from: $0.reset)))"
                }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct HistoryView: View {
    @ObservedObject var store: Store
    @AppStorage("historyDays") private var days = 7
    @State private var short = false
    @State private var series: [Series] = []
    @State private var to = Date()
    @State private var loaded = false

    var from: Date { to.addingTimeInterval(-Double(days) * 86400) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker(T("Period"), selection: $days) {
                    Text(T("Day")).tag(1); Text(T("Week")).tag(7); Text(T("Month")).tag(30); Text(T("3 months")).tag(90)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Picker(T("Quota"), selection: $short) {
                    Text(T("Week and month")).tag(false); Text(T("5 hours")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: HistoryLog.dir)) } label: { Image(systemName: "folder") }
                    .help(T("Show the data files"))
            }
            .padding(14)
            Divider()
            if loaded && series.isEmpty {
                Text(T("No history for this period yet."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(series) { SeriesChart(series: $0, from: from, to: to) }
                    }
                    .padding(14)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .task(id: "\(days) \(short) \(store.lastRefresh?.timeIntervalSince1970 ?? 0)") { await load() }
    }

    func load() async {
        let end = Date(), start = end.addingTimeInterval(-Double(days) * 86400)
        let accounts = store.accounts, short = short
        let result = await Task.detached {
            Series.build(HistoryLog.load(since: start), accounts: accounts, short: short)
        }.value
        guard !Task.isCancelled else { return }
        to = end
        series = result
        loaded = true
    }
}

@MainActor
enum HistoryWindow {
    private static var window: NSWindow?

    static func show(_ store: Store) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = T("Quota history")
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: HistoryView(store: store))
            w.center()
            w.setFrameAutosaveName("history")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
