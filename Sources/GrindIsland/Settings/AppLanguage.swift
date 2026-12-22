import Foundation

/// The language of the app (設定 › 一般 › 語言), kept where macOS itself keeps it for one app (System Settings ›
/// Language & Region › Applications), so both places show the same choice. Read by the system at launch: changing it
/// needs a restart. The strings in the code are Traditional Chinese; `Support/en.lproj` has their English.
enum AppLanguage: String, CaseIterable {
    case system = "", chinese = "zh-Hant", english = "en"

    var label: String {
        switch self {
        case .system: return String(localized: "跟隨系統")
        case .chinese: return "繁體中文"   // a language is named in itself, whatever is shown now
        case .english: return "English"
        }
    }

    private static let key = "AppleLanguages"

    /// Read from the app's own domain: plain `UserDefaults` falls through to the system-wide list.
    static var chosen: AppLanguage {
        of(UserDefaults.standard.persistentDomain(forName: appDomain)?[key] as? [String])
    }

    static func of(_ saved: [String]?) -> AppLanguage {
        guard let first = saved?.first else { return .system }
        return first.hasPrefix("zh") ? .chinese : first.hasPrefix("en") ? .english : .system
    }

    func choose() {
        if self == .system { UserDefaults.standard.removeObject(forKey: Self.key) }
        else { UserDefaults.standard.set([rawValue], forKey: Self.key) }
    }

    static var appDomain: String { Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName }

    /// Whether the text on screen is Chinese: asks the string table itself, so numbers and widths always match the words.
    static let showsChinese = String(localized: "萬") == "萬"
}
