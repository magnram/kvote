import XCTest
@testable import Kvote

final class KvoteTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func window(_ label: String, used: Double, minutes: Int, resetsIn hours: Double = 48) -> QuotaWindow {
        QuotaWindow(label: label, usedPercent: used, resetsAt: now.addingTimeInterval(hours * 3600), windowMinutes: minutes)
    }

    func state(_ windows: QuotaWindow...) -> AccountState { AccountState(windows: windows, updatedAt: now) }

    // MARK: Reading codexbar's JSON

    func testParsesClaudeWindowsWithModelLimits() throws {
        let json = """
        [{"rateWindowLabels": {"primary": "Session", "secondary": "Weekly"},
          "usage": {"accountEmail": "me@example.com", "loginMethod": "Max",
            "primary": {"usedPercent": 10, "windowMinutes": 300, "resetsAt": "2027-01-15T10:00:00Z"},
            "secondary": {"usedPercent": 40, "windowMinutes": 10080, "resetsAt": "2027-01-18T10:00:00.123Z"},
            "extraRateWindows": [
              {"title": "Fable only", "window": {"usedPercent": 60, "windowMinutes": 10080}},
              {"title": "Hidden", "usageKnown": false, "window": {"usedPercent": 0, "windowMinutes": 10080}}]}}]
        """
        guard case let .ok(windows, resets, email, plan)? = Fetcher.parse(Data(json.utf8), provider: "claude")
        else { return XCTFail("not parsed") }
        XCTAssertEqual(windows.map(\.label), ["5 hours", "Week", "Fable · week"])
        XCTAssertEqual(windows.map(\.remaining), [90, 60, 40])
        XCTAssertNotNil(windows[1].resetsAt)
        XCTAssertTrue(resets.isEmpty)
        XCTAssertEqual(email, "me@example.com")
        XCTAssertEqual(plan, "Max")
    }

    func testCountsCodexResetsThatHaveNoDetails() {
        let json = """
        [{"usage": {"primary": {"usedPercent": 5, "windowMinutes": 10080},
          "providerCost": {"used": 25, "limit": 100},
          "codexResetCredits": {"availableCount": 2, "credits": [
            {"status": "available", "expiresAt": "2027-01-18T10:00:00Z"}, {"status": "used"}]}}}]
        """
        guard case let .ok(windows, resets, _, _)? = Fetcher.parse(Data(json.utf8), provider: "codex")
        else { return XCTFail("not parsed") }
        XCTAssertEqual(windows.map(\.label), ["Week", "Credits · month"])
        XCTAssertEqual(resets.map { $0.expires != nil }, [true, false])
    }

    func testRejectsOutputWithoutUsage() {
        XCTAssertNil(Fetcher.parse(Data("Error: no login".utf8), provider: "claude"))
        XCTAssertNil(Fetcher.parse(Data(#"[{"error": "x"}]"#.utf8), provider: "claude"))
    }

    // MARK: Finding accounts

    /// A home folder with these files.
    func home(_ files: [String: String]) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appending(path: "kvote-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for (name, text) in files {
            let file = dir.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return dir.path
    }

    func login(_ account: String, _ organisation: String = "o") -> String {
        #"{"oauthAccount": {"accountUuid": "\#(account)", "organizationUuid": "\#(organisation)"}}"#
    }

    func testFindsEachLoginOnce() throws {
        let h = try home([
            ".claude.json": login("me"), ".claude/x": "",
            ".claude-side-project/.claude.json": login("me", "other"),
            ".claude-copy/.claude.json": login("me"),
            ".claude-api-key/.claude.json": "{}",
            ".codex-work/auth.json": "", ".codex/config.toml": "",
        ])
        let found = AccountFinder.unlisted(AccountFinder.logins(home: h), in: [], home: h)
        XCTAssertEqual(found.map(\.name), ["Claude", "Claude Side project", "Codex Work"])
        XCTAssertEqual(found.map(\.short), ["Claude", "Side project", "Work"])
        XCTAssertEqual(found.map(\.configDir), [nil, "~/.claude-side-project", nil])
        XCTAssertEqual(found.last?.codexHome, "~/.codex-work")
    }

    func testOffersOnlyLoginsThatAreNotListed() throws {
        let h = try home([
            ".claude.json": login("a"), ".claude/x": "", ".claude-b/.claude.json": login("b"),
            ".claude-a2/.claude.json": login("a"), ".codex/auth.json": "",
        ])
        let listed = [
            AccountConfig(name: "Codex", short: "C", provider: "claude", configDir: h + "/.claude/"),
            AccountConfig(name: "Gemini", short: "G", provider: "antigravity"),
        ]
        let found = AccountFinder.unlisted(AccountFinder.logins(home: h), in: listed, home: h)
        XCTAssertEqual(found.map(\.name), ["Claude B", "Codex 2"], "same login as the listed one, and a taken name")
    }

    func testAddingAccountsKeepsUnknownFields() throws {
        let h = try home(["accounts.json": #"[{"name": "A", "short": "A", "provider": "claude", "mine": 1}]"#, "bad.json": "[{"])
        let path = h + "/accounts.json", new = [AccountConfig(name: "B", short: "B", provider: "codex")]
        try AccountFile.add(new, to: path)
        guard case let .accounts(list) = AccountFile.read(path) else { return XCTFail("not readable") }
        XCTAssertEqual(list.map(\.name), ["A", "B"])
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("\"mine\""))

        XCTAssertThrowsError(try AccountFile.add(new, to: h + "/bad.json"))
        guard case .invalid = AccountFile.read(h + "/bad.json") else { return XCTFail("should be unreadable") }
        XCTAssertEqual(try String(contentsOfFile: h + "/bad.json", encoding: .utf8), "[{", "a broken file is left alone")
        guard case .missing = AccountFile.read(h + "/none.json") else { return XCTFail("should be missing") }
    }

    func testRejectsTwoAccountsWithOneName() throws {
        let one = #"{"name": "A", "short": "A", "provider": "claude"}"#
        let h = try home(["twice.json": "[\(one), \(one)]"])
        guard case .invalid = AccountFile.read(h + "/twice.json") else { return XCTFail("should be invalid") }
    }

    func testBrokenResetFileIsNotAnEmptyList() throws {
        let h = try home(["bad.json": "[{"])
        XCTAssertThrowsError(try SavedReset.load(h + "/bad.json"))
        XCTAssertEqual(try SavedReset.load(h + "/none.json"), [])
        let reset = SavedReset(account: "A", expires: now)
        try SavedReset.save([reset], h + "/new/resets.json")
        XCTAssertEqual(try SavedReset.load(h + "/new/resets.json"), [reset])
    }

    // MARK: Running codexbar

    func testCommandThatHangsStillAnswers() async {
        // The child ignores the request to stop and keeps the output open.
        let start = Date()
        let (status, _, _) = await Fetcher.run("/bin/sh", ["-c", "trap '' TERM; perl -e 'select undef, undef, undef, 12'"], [:], timeout: 0.5)
        XCTAssertEqual(status, -1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testLongOutputArrivesWhole() async {
        let (status, out, _) = await Fetcher.run("/bin/sh", ["-c", "head -c 1000000 /dev/zero"], [:])
        XCTAssertEqual(status, 0)
        XCTAssertEqual(out.count, 1_000_000)
    }

    func testCommandOutput() async {
        let (status, out, err) = await Fetcher.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], [:])
        XCTAssertEqual(status, 3)
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "out\n")
        XCTAssertEqual(err, "err\n")
    }

    // MARK: What the list shows

    func testHidesFiveHourWindowWhenTheWeekHasLessLeft() {
        let s = state(window("5 hours", used: 0, minutes: 300), window("Week", used: 95, minutes: 10080))
        XCTAssertEqual(s.visibleWindows(now).map(\.label), ["Week"])
        let t = state(window("5 hours", used: 0, minutes: 300), window("Week", used: 50, minutes: 10080))
        XCTAssertEqual(t.visibleWindows(now).count, 2)
    }

    func testAccountIsEmptyOnlyWhenALongWindowIsEmpty() {
        XCTAssertNil(state(window("5 hours", used: 100, minutes: 300), window("Week", used: 50, minutes: 10080)).emptyWindow(now))
        XCTAssertNil(state(window("Fable · week", used: 100, minutes: 10080), window("Week", used: 50, minutes: 10080)).emptyWindow(now))
        XCTAssertEqual(state(window("Week", used: 100, minutes: 10080)).emptyWindow(now)?.label, "Week")
        XCTAssertNil(state(window("Week", used: 100, minutes: 10080, resetsIn: -1)).emptyWindow(now), "the reset has passed")
    }

    // MARK: Saved resets

    func testSeesWhichResetWasTaken() {
        let old = [window("Week", used: 80, minutes: 10080), window("Fable · week", used: 60, minutes: 10080)]
        let full = [window("Week", used: 0, minutes: 10080), window("Fable · week", used: 0, minutes: 10080)]
        let fable = [window("Week", used: 50, minutes: 10080), window("Fable · week", used: 0, minutes: 10080)]
        XCTAssertEqual(SavedReset.taken(old: old, new: full), .full)
        XCTAssertEqual(SavedReset.taken(old: old, new: fable), .fable)
        XCTAssertNil(SavedReset.taken(old: old, new: old))
        let nextWeek = [window("Week", used: 0, minutes: 10080, resetsIn: 48 + 168)]
        XCTAssertNil(SavedReset.taken(old: old, new: nextWeek), "an ordinary weekly reset")
    }

    // MARK: History

    func testHistoryListsWhatWasUnusedAtAReset() {
        let t = Int(now.timeIntervalSince1970), week = 7 * 86400
        let a = AccountConfig(name: "A", short: "A", provider: "claude")
        let readings = [
            Reading(at: t - 3600, account: "A", label: "Week", used: 70, resetsAt: t, minutes: 10080),
            Reading(at: t + 600, account: "A", label: "Week", used: 0, resetsAt: t + week, minutes: 10080),
        ]
        let series = Series.build(readings, accounts: [a], short: false)
        XCTAssertEqual(series.count, 1)
        XCTAssertEqual(series[0].unused.map(\.left), [30])
        XCTAssertTrue(Series.build(readings, accounts: [a], short: true).isEmpty)
    }

    // MARK: Text

    func testFormats() {
        XCTAssertEqual(Fmt.countdown(now.addingTimeInterval(2 * 86400 + 3 * 3600), now), "2 d 3 h")
        XCTAssertEqual(Fmt.countdown(now.addingTimeInterval(3 * 3600 + 240), now), "3 h 4 m")
        XCTAssertEqual(Fmt.countdown(now.addingTimeInterval(-5), now), "0 m")
        XCTAssertEqual(T("%ld%% left", 40), "40% left")
        XCTAssertEqual(Fmt.label("Fable · week"), "Fable · week")
        XCTAssertEqual(Fmt.label("100% x"), "100% x")
    }

    /// A key that is missing, or takes other arguments, would show English text or crash in Norwegian.
    func testNorwegianHasEveryTextWithTheSameArguments() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let nb = try XCTUnwrap(NSDictionary(contentsOf: root.appending(path: "Resources/nb.lproj/Localizable.strings")) as? [String: String])
        func arguments(_ s: String) -> [String] {
            s.matches(of: #/%(%|@|ld)/#).map { String($0.output.1) }.filter { $0 != "%" }
        }
        for (key, text) in nb { XCTAssertEqual(arguments(key), arguments(text), key) }

        let folder = root.appending(path: "Sources/Kvote")
        var found = 0
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: #/\bT\("([^"]+)"/#) {
                found += 1
                XCTAssertNotNil(nb[String(match.output.1)], "\(file.lastPathComponent): \(match.output.1)")
            }
        }
        XCTAssertGreaterThan(found, 40)
    }
}
