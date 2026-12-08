import Foundation

/// Google's navigation speaks the app's language, and has no setting of its own. In Thailand the Russian Google gives
/// street names in Thai letters; the English one gives English names. So «Названия дорог по-английски» (Settings →
/// Карта Google, on by default) makes English this app's language (`AppleLanguages` of the app only, as iOS's own
/// per-app language does — the phone stays Russian). Vera's screens are written in Russian and stay so; her voice
/// says the command in Russian and the road's English name in the iPhone's English voice. Takes effect on the next
/// launch.
enum NavLanguage {
    static let key = "vera.nav.englishNames"

    static var english: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key); apply() }
    }

    /// At launch (and when switched): this app's language list.
    static func apply() {
        if english { UserDefaults.standard.set(["en", "ru"], forKey: "AppleLanguages") }
        else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
    }

    /// Whether the running process already speaks English to Google (the switch works from the next launch).
    static var activeNow: Bool { Locale.preferredLanguages.first?.hasPrefix("en") ?? false }
}

extension Date {
    /// Clock time the Russian way (24 h) whatever the app's language is.
    var ruTime: String { formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: "ru_RU"))) }
}
