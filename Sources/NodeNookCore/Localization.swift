import Foundation

/// Foundation string tables shared by the executable and reusable core.
/// Only presentation is localized; persisted identifiers and remote commands are not.
public enum L10n {
    private final class Selection: @unchecked Sendable {
        let lock = NSLock()
        var value = "system"
    }
    private static let selection = Selection()
    public static var language: String {
        get { selection.lock.withLock { selection.value } }
        set { selection.lock.withLock { selection.value = ["en", "zh-Hans"].contains(newValue) ? newValue : "system" } }
    }
    public static var resolvedLanguage: String {
        let chosen = language
        if chosen != "system" { return chosen }
        return Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages).first ?? "en"
    }
    private static var localizedBundle: Bundle {
        guard let path = Bundle.module.path(forResource: resolvedLanguage, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return Bundle.module }
        return bundle
    }
    public static func text(_ key: String) -> String {
        localizedBundle.localizedString(forKey: key, value: key, table: "Localizable")
    }
    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale(identifier: resolvedLanguage), arguments: arguments)
    }
}
