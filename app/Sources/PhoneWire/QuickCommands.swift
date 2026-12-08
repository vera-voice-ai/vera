import Foundation

/// «Вера, …» while Vera is not active: a quick command done right on the phone — no Hermes, no model, no link to the
/// Mac. «Привет, Вера» (or the button) is the other thing: active mode, where every phrase, «Вера, …» included, goes to
/// Hermes. Mechanics without meaning: the name first, then one of the fixed commands below, the whole rest of the phrase
/// as it is; anything else is answered «Команда не найдена».
/// The table is shared by the phone (which does the commands) and the Mac (which does the music ones on its own player,
/// in any mode, `VoiceModel.musicCommand`, and shows them all): one source, so the schemes cannot differ from what works.
public enum QuickCommand: String, CaseIterable, Sendable {
    case pause, resume, next, previous, louder, quieter, home, work, routeStatus, routeStop

    /// The commands, as said after «Вера». The whole rest of the phrase must be one of these (lower case, «ё» as «е»).
    public static let table: [QuickCommand: [String]] = [
        .pause: ["стоп", "пауза", "останови", "остановись", "стоп музыка", "пауза музыка"],
        .resume: ["играй", "продолжи", "продолжай", "включи музыку", "музыка", "играй музыку"],
        .next: ["дальше", "следующий", "следующий трек", "следующая", "следующая песня", "вперед", "переключи"],
        .previous: ["назад", "предыдущий", "предыдущий трек", "предыдущая", "предыдущая песня"],
        .louder: ["громче", "погромче"],
        .quieter: ["тише", "потише"],
        .home: ["домой", "маршрут домой", "поехали домой", "едем домой", "веди домой"],
        .work: ["на работу", "маршрут на работу", "поехали на работу", "едем на работу", "веди на работу"],
        .routeStatus: ["сколько ехать", "сколько осталось", "сколько еще", "когда приедем", "где мы"],
        .routeStop: ["отмени маршрут", "закончи маршрут", "стоп маршрут", "сбрось маршрут", "убери маршрут"],
    ]

    public enum Parsed: Equatable, Sendable {
        /// Not addressed to Vera by name (or only the name): nothing to do.
        case notAddressed
        case command(QuickCommand)
        /// «Вера, <something>» that is not a command.
        case unknown(String)
    }

    public static let name = "вера"

    public static func parse(_ text: String) -> Parsed {
        let words = Self.words(text)
        guard words.first == name, words.count > 1 else { return .notAddressed }
        let rest = words.dropFirst().joined(separator: " ")
        for (command, phrases) in table where phrases.contains(rest) { return .command(command) }
        return .unknown(rest)
    }

    /// Lower case, «ё» as «е», letters and digits only.
    public static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Music commands answer with a short sound (the music is not talked over); the route ones — in words.
    public var isMusic: Bool { [.pause, .resume, .next, .previous, .louder, .quieter].contains(self) }

    /// What it does, for the schemes.
    public var title: String {
        switch self {
        case .pause: "музыка — пауза"
        case .resume: "музыка — играть"
        case .next: "следующий трек"
        case .previous: "предыдущий трек"
        case .louder: "музыка громче"
        case .quieter: "музыка тише"
        case .home: "маршрут домой и ведение"
        case .work: "маршрут на работу и ведение"
        case .routeStatus: "сколько ехать, когда приезд"
        case .routeStop: "сбросить маршрут"
        }
    }

    /// How the phone answers: a short sound for the music, words for the route.
    public var answer: String { isMusic ? "звук" : "голос" }

    /// The commands in the order the schemes list them.
    public static let shown: [QuickCommand] = [.pause, .resume, .next, .previous, .louder, .quieter, .home, .work, .routeStatus, .routeStop]
    /// What is said for anything else after «Вера,».
    public static let notFound = "Команда не найдена"
}
