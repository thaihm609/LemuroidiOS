import SwiftUI

/// Interface language.
///
/// The Vietnamese source strings double as lookup keys. Every language (Vietnamese included)
/// has a `Resources/<code>.lproj/Localizable.strings`; to add a language, drop in a new
/// `.lproj` folder and add its code to `AppLanguage` and `CFBundleLocalizations` in project.yml.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, vi, en

    static let storageKey = "appLanguage"

    var id: String { rawValue }

    /// Name shown in the language picker (each language in its own language).
    var displayName: String {
        switch self {
        case .system: return L("Theo hệ thống")
        case .vi: return "Tiếng Việt"
        case .en: return "English"
        }
    }

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Locale injected in the SwiftUI environment so `Text("…")` picks the chosen language.
    var locale: Locale {
        self == .system ? Locale.current : Locale(identifier: rawValue)
    }
}

enum Localizer {
    private static func bundle(for code: String) -> Bundle? {
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    /// Translation of `key` in the language chosen in Settings (the key itself when missing).
    static func string(_ key: String) -> String {
        let language = AppLanguage.current
        if language == .system {
            return NSLocalizedString(key, comment: "")
        }
        guard let bundle = bundle(for: language.rawValue) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

/// Localized string for code paths that cannot use `Text("…")` (toasts, errors, computed titles).
func L(_ key: String) -> String {
    Localizer.string(key)
}

/// Localized format string; placeholders: `%lld` for Int, `%@` for String.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: Localizer.string(key), arguments: arguments)
}
