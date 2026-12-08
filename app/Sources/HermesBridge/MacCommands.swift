import Foundation

/// What the Mac does by itself when told — mechanics without meaning: «Вера, <фраза>», the whole rest of the phrase one
/// of the table's (lower case, «ё» as «е»), or «Вера, открой <приложение>». The same actions are the core's tool
/// `mac_control` (plugin vera-mac), so free speech («сделай потише, я на созвоне») goes through Hermes to the same hands.
/// The raw values are the tool's action names; the plugin's tests check them against this table.
public enum MacAction: String, CaseIterable, Sendable {
    case volumeUp = "volume_up", volumeDown = "volume_down", mute, unmute
    case screenOff = "screen_off", lock, sleep
    case time, date, battery
    case playPause = "play_pause", next, previous
    case brightnessUp = "brightness_up", brightnessDown = "brightness_down"
    case keyboardUp = "keyboard_up", keyboardDown = "keyboard_down"
    case dark, light
    case focusOn = "focus_on", focusOff = "focus_off"
    case open

    /// The phrases after «Вера,» (whole). `open` is «открой / запусти» + the app's name, parsed apart.
    public static let table: [MacAction: [String]] = [
        .volumeUp: ["звук громче", "громкость больше", "прибавь звук", "погромче звук"],
        .volumeDown: ["звук тише", "громкость меньше", "убавь звук", "потише звук"],
        .mute: ["без звука", "выключи звук", "отключи звук"],
        .unmute: ["включи звук", "верни звук"],
        .screenOff: ["погаси экран", "выключи экран"],
        .lock: ["заблокируй", "заблокируй мак", "блокировка"],
        .sleep: ["спать", "усни", "усыпи мак", "спящий режим"],
        .time: ["сколько времени", "который час", "время"],
        .date: ["какое число", "какое сегодня число", "какой сегодня день"],
        .battery: ["сколько батареи", "сколько заряда", "заряд", "батарея"],
        .brightnessUp: ["ярче", "экран ярче", "прибавь яркость"],
        .brightnessDown: ["темнее", "экран темнее", "убавь яркость"],
        .keyboardUp: ["подсветка ярче", "включи подсветку", "подсветка"],
        .keyboardDown: ["подсветка тише", "выключи подсветку", "подсветка темнее"],
        .dark: ["темная тема", "темный режим"],
        .light: ["светлая тема", "светлый режим"],
        .focusOn: ["не беспокоить", "включи не беспокоить"],
        .focusOff: ["выключи не беспокоить", "можно беспокоить"],
    ]
    public static let openWords = ["открой", "запусти"]

    public enum Parsed: Equatable, Sendable {
        case action(MacAction)
        case open(String)
    }

    /// «Вера, звук тише» → `.action(.volumeDown)`; «Вера, открой телеграм» → `.open("телеграм")`; else nil.
    public static func parse(_ text: String) -> Parsed? {
        let w = words(text)
        guard w.first == "вера", w.count > 1 else { return nil }
        let rest = w.dropFirst().joined(separator: " ")
        for (action, phrases) in table where phrases.contains(rest) { return .action(action) }
        if w.count > 2, openWords.contains(w[1]) { return .open(w.dropFirst(2).joined(separator: " ")) }
        return nil
    }

    /// Lower case, «ё» as «е», letters and digits only (as `QuickCommand`).
    public static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// What it does, for the board.
    public var title: String {
        switch self {
        case .volumeUp: "звук Мака громче"
        case .volumeDown: "звук Мака тише"
        case .mute: "звук выключить"
        case .unmute: "звук включить"
        case .screenOff: "погасить экран"
        case .lock: "заблокировать экран"
        case .sleep: "усыпить Мак — переспросит"
        case .time: "сколько времени — голосом"
        case .date: "какое число — голосом"
        case .battery: "заряд батареи — голосом"
        case .playPause: "пауза / играть в любом приложении"
        case .next: "следующий трек в любом приложении"
        case .previous: "предыдущий трек в любом приложении"
        case .brightnessUp: "экран ярче"
        case .brightnessDown: "экран темнее"
        case .keyboardUp: "подсветка клавиатуры ярче"
        case .keyboardDown: "подсветка клавиатуры тише"
        case .dark: "тёмная тема"
        case .light: "светлая тема"
        case .focusOn: "не беспокоить — вкл"
        case .focusOff: "не беспокоить — выкл"
        case .open: "открыть приложение"
        }
    }

    /// The board's order.
    public static let shown: [MacAction] = [.volumeUp, .volumeDown, .mute, .unmute, .brightnessUp, .brightnessDown,
                                            .keyboardUp, .keyboardDown, .screenOff, .lock, .sleep, .dark, .light,
                                            .focusOn, .focusOff, .time, .date, .battery]
}
