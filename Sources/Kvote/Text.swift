// Text and formats. The keys are the English text; Resources/<language>.lproj has the translations.

import Foundation

func T(_ key: String, _ args: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    // A key without arguments can still hold %%, so it goes through the formatter as well.
    return String(format: format, arguments: args)
}

enum Fmt {
    /// The language the app runs in, with the region of the Mac when the two agree.
    static let locale: Locale = {
        let lang = Bundle.main.preferredLocalizations.first ?? "en"
        if lang == "nb" { return Locale(identifier: "nb_NO") }
        return Locale.current.language.languageCode?.identifier == lang ? .current : Locale(identifier: "en_GB")
    }()

    static func countdown(_ to: Date, _ now: Date) -> String {
        let s = max(0, Int(to.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return T("%ld d %ld h", d, h) }
        if h > 0 { return T("%ld h %ld m", h, m) }
        return T("%ld m", m)
    }

    private static func formatter(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    static let timeF = formatter("jmm")
    static let dayF = formatter("EEEdMMMjmm")
    static let shortDay = formatter("dMMM")

    static func absolute(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? T("at %@", timeF.string(from: d)) : dayF.string(from: d)
    }

    /// Quota labels are stored in English, as «Week» or «Fable · week».
    static func label(_ stored: String) -> String {
        stored.components(separatedBy: " · ").map { T($0.replacingOccurrences(of: "%", with: "%%")) }.joined(separator: " · ")
    }
}
