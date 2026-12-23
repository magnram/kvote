// The account list: finds the Claude and Codex logins on this Mac and keeps accounts.json.

import Foundation

enum AccountFinder {
    struct Found {
        var account: AccountConfig
        /// The same login in two folders gives the same identity. nil when the folder does not tell.
        var identity: String?
    }

    /// Claude Code: `~/.claude` and `~/.claude-*`. Codex: `~/.codex` and `~/.codex-*`. Only folders with a login.
    static func logins(home: String) -> [Found] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).sorted()
        func folders(_ base: String) -> [String] { names.filter { $0 == base || $0.hasPrefix(base + "-") } }
        let claude = folders(".claude").compactMap { folder -> Found? in
            let isDefault = folder == ".claude"
            // Claude Code keeps this file next to the default folder, but inside any other one.
            guard let id = claudeIdentity("\(home)/\(isDefault ? "" : folder + "/").claude.json") else { return nil }
            var a = named("Claude", folder, provider: "claude", source: "cli")
            if !isDefault { a.configDir = "~/" + folder }
            return Found(account: a, identity: id)
        }
        let codex = folders(".codex").compactMap { folder -> Found? in
            // The file holds the tokens, so it is not opened.
            guard FileManager.default.fileExists(atPath: "\(home)/\(folder)/auth.json") else { return nil }
            var a = named("Codex", folder, provider: "codex", source: "oauth")
            if folder != ".codex" { a.codexHome = "~/" + folder }
            return Found(account: a, identity: nil)
        }
        return claude + codex
    }

    /// The logins that no listed account uses, each login once.
    static func unlisted(_ found: [Found], in listed: [AccountConfig], home: String) -> [AccountConfig] {
        func folder(_ a: AccountConfig) -> String {
            let path = (a.provider == "codex" ? a.codexHome : a.configDir) ?? "~/." + a.provider
            let full = path.hasPrefix("~") ? home + path.dropFirst() : path
            return a.provider + "|" + (full as NSString).standardizingPath
        }
        let listedFolders = Set(listed.map(folder))
        var identities = Set(found.filter { listedFolders.contains(folder($0.account)) }.compactMap(\.identity))
        var names = Set(listed.map(\.name))
        return found.compactMap { f in
            guard !listedFolders.contains(folder(f.account)) else { return nil }
            if let id = f.identity, !identities.insert(id).inserted { return nil }
            var a = f.account
            var n = 2
            while !names.insert(a.name).inserted { a.name = "\(f.account.name) \(n)"; n += 1 }
            return a
        }
    }

    /// `.claude-side-project` becomes «Claude Side project».
    private static func named(_ tool: String, _ folder: String, provider: String, source: String) -> AccountConfig {
        let rest = folder.split(separator: "-").dropFirst().joined(separator: " ")
        let short = rest.prefix(1).uppercased() + rest.dropFirst()
        return AccountConfig(name: short.isEmpty ? tool : "\(tool) \(short)", short: short.isEmpty ? tool : short,
                             provider: provider, source: source)
    }

    /// Account and organisation: one person can be in several. nil without a claude.ai login.
    private static func claudeIdentity(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let login = json["oauthAccount"] as? [String: Any],
              let account = login["accountUuid"] as? String else { return nil }
        return account + "|" + (login["organizationUuid"] as? String ?? "")
    }
}

enum AccountFile {
    enum Content { case missing, invalid(String), accounts([AccountConfig]) }

    static func read(_ path: String) -> Content {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let data = FileManager.default.contents(atPath: path),
              let list = try? JSONDecoder().decode([AccountConfig].self, from: data)
        else { return .invalid(T("accounts.json has an error, so your last change is not used.")) }
        // The name is the key for numbers, history and saved resets.
        var names = Set<String>()
        if let twice = list.first(where: { !names.insert($0.name).inserted }) {
            return .invalid(T("Two accounts in accounts.json have the name %@, so your last change is not used.", twice.name))
        }
        return .accounts(list)
    }

    /// Adds accounts and keeps everything else in the file, also fields that Kvote does not know.
    static func add(_ new: [AccountConfig], to path: String) throws {
        var list: [Any] = []
        if FileManager.default.fileExists(atPath: path) {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            guard let old = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw CocoaError(.fileReadCorruptFile) }
            list = old
        }
        list += try JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [Any] ?? []
        let data = try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
