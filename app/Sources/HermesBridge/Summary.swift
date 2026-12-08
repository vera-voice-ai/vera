import Foundation

/// The owner's day as Vera counts it (docs/cases.md, «Сводка»). Mechanics, not decisions: the day starts at 04:00 (a
/// night spent working is still «yesterday»), the night is 23:00–05:00 — then no summary is offered: at the computer at
/// night the owner is in a creative flow or resting, help yes, a summary no. From 18:00 — the evening, one more offer.
public enum VeraDay {
    public static let startHour = 4
    public static let nightFrom = 23
    public static let nightTo = 5
    public static let eveningFrom = 18

    public enum Slot: String, Codable, Sendable { case day, evening }

    public static func isNight(_ d: Date, calendar: Calendar = .current) -> Bool {
        let h = calendar.component(.hour, from: d)
        return h >= nightFrom || h < nightTo
    }

    /// The Vera day a moment belongs to: its date, the day turning at 04:00.
    public static func key(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d.addingTimeInterval(-Double(startHour) * 3600))
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Which offer a moment may use: none at night, the day's before 18:00, the evening's after.
    public static func slot(_ d: Date, calendar: Calendar = .current) -> Slot? {
        if isNight(d, calendar: calendar) { return nil }
        return calendar.component(.hour, from: d) >= eveningFrom ? .evening : .day
    }
}

/// The offers made in a Vera day: at most one in the day and one in the evening, whatever the answer (or none).
public struct SummaryOffers: Codable, Equatable, Sendable {
    public var day: String
    public var used: [VeraDay.Slot]

    public init(day: String = "", used: [VeraDay.Slot] = []) { self.day = day; self.used = used }

    public func canOffer(at d: Date, calendar: Calendar = .current) -> Bool {
        guard let slot = VeraDay.slot(d, calendar: calendar) else { return false }
        return day != VeraDay.key(d, calendar: calendar) || !used.contains(slot)
    }

    public mutating func mark(at d: Date, calendar: Calendar = .current) {
        guard let slot = VeraDay.slot(d, calendar: calendar) else { return }
        let k = VeraDay.key(d, calendar: calendar)
        if day != k { day = k; used = [] }
        if !used.contains(slot) { used.append(slot) }
    }
}

/// A case's report as the summary sees it (plugin vera-cases: the executor's latest result, heard or not).
public struct SummaryReport: Equatable, Sendable {
    public let caseId: String
    public let caseTitle: String
    public let id: String
    public let at: Date?
    public let say: String
    public let important: Bool
    public let heard: Bool

    public init(caseId: String, caseTitle: String, id: String, at: Date?, say: String, important: Bool, heard: Bool) {
        self.caseId = caseId; self.caseTitle = caseTitle; self.id = id; self.at = at
        self.say = say; self.important = important; self.heard = heard
    }
}

/// What is offered and what is said — by rules, never by meaning: the phrases are the executors' own (`say`).
public enum SummaryPlan {
    /// A report older than this is not offered (the executor's next run replaces it anyway).
    public static let maxAge: TimeInterval = 24 * 3600
    /// Phrases said aloud; the rest is «ещё N — в Делах».
    public static let spoken = 3

    /// Not heard, not stale: important first, then in the order they came.
    public static func fresh(_ reports: [SummaryReport], now: Date) -> [SummaryReport] {
        reports.filter { r in !r.heard && (r.at.map { now.timeIntervalSince($0) < maxAge } ?? true) }
            .sorted { a, b in
                if a.important != b.important { return a.important }
                return (a.at ?? .distantPast) < (b.at ?? .distantPast)
            }
    }

    /// The day's reports, heard or not (for «Вера, повтори сводку»), in the order they are told.
    public static func recent(_ reports: [SummaryReport], now: Date) -> [SummaryReport] {
        reports.filter { r in r.at.map { now.timeIntervalSince($0) < maxAge } ?? true }
            .sorted { a, b in
                if a.important != b.important { return a.important }
                return (a.at ?? .distantPast) < (b.at ?? .distantPast)
            }
    }

    /// «Мария, есть сводка: утро и скаут. Рассказать?»
    public static func offer(_ reports: [SummaryReport], owner: String?) -> String {
        let names = reports.map { $0.caseTitle.lowercased() }
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " и " + names.last! : names.first ?? ""
        let head = owner.map { "\($0), есть сводка" } ?? "Есть сводка"
        return list.isEmpty ? "\(head). Рассказать?" : "\(head): \(list). Рассказать?"
    }

    /// The lines to say and the reports they cover (marked heard after); asks waiting in «Дела» are counted at the end.
    public static func tell(_ reports: [SummaryReport], asks: Int) -> (lines: [String], said: [SummaryReport]) {
        let said = Array(reports.prefix(spoken))
        var lines = said.map { r in
            let s = r.say.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.last.map { ".!?…".contains($0) } == true ? s : s + "."
        }
        let rest = reports.count - said.count
        var tail: [String] = []
        if rest > 0 { tail.append("ещё \(rest) \(plural(rest, "отчёт", "отчёта", "отчётов"))") }
        if asks > 0 { tail.append("\(asks) \(plural(asks, "вопрос ждёт", "вопроса ждут", "вопросов ждут")) ответа") }
        if !tail.isEmpty { lines.append(tail.joined(separator: " и ").capitalizedFirst + " — в Делах.") }
        return (lines, said)
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }
}

/// Why the summary speaks or keeps quiet now — one line for the board, by the same rules the voice follows.
public enum SummaryStatus {
    public struct Inputs: Sendable {
        public var now: Date, fresh: Int, offers: SummaryOffers, here: Bool, idle: TimeInterval, busy: Bool, asking: Bool, telling: Bool
        public var last: (at: Date, outcome: String)?
        /// The microphone is open (recording or Vera active): only then is the summary offered aloud.
        public var micOn: Bool
        public init(now: Date, fresh: Int, offers: SummaryOffers, here: Bool, idle: TimeInterval, busy: Bool, asking: Bool,
                    telling: Bool, last: (at: Date, outcome: String)?, micOn: Bool = true) {
            self.now = now; self.fresh = fresh; self.offers = offers; self.here = here; self.idle = idle
            self.busy = busy; self.asking = asking; self.telling = telling; self.last = last; self.micOn = micOn
        }
    }

    public static func line(_ i: Inputs, away: TimeInterval, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = calendar.timeZone
        let lastText = i.last.flatMap { l in VeraDay.key(l.at, calendar: calendar) == VeraDay.key(i.now, calendar: calendar)
            ? "\(f.string(from: l.at)) — \(l.outcome)" : nil }
        if i.telling { return "рассказываю" }
        if i.asking { return "спросила «Рассказать?» — слушаю только «да» или «потом»" }
        if VeraDay.isNight(i.now, calendar: calendar) { return "ночь 23–05 — сводку не предлагаю" }
        if i.fresh == 0 { return lastText.map { "новых отчётов нет · \($0)" } ?? "новых отчётов нет" }
        if !i.offers.canOffer(at: i.now, calendar: calendar) {
            let next = VeraDay.slot(i.now, calendar: calendar) == .day ? "вечером, с 18:00" : "завтра"
            return "уже спрашивала\(lastText.map { " (\($0))" } ?? "") · снова — \(next)"
        }
        if !i.micOn { return "микрофон выключен — молчу; предложу, когда включишь слушание" }
        if !i.here {
            return i.idle >= away ? "отошёл \(Int(i.idle / 60)) мин — предложу, когда сядешь за Мак" : "предложу, когда тронешь клавиатуру"
        }
        if i.busy { return "предложу, когда Вера освободится" }
        return "сейчас предложу"
    }
}

/// The owner's answer to «Рассказать?» — the whole phrase, like the answer to a permission (`VoiceApproval`).
public enum SummaryAnswer: Sendable, Equatable {
    case yes, later

    public static let yesWords = VoiceApproval.yes + ["расскажи", "рассказывай", "давай расскажи", "слушаю", "конечно"]
    public static let laterWords = VoiceApproval.no + ["позже", "потом", "не сейчас", "нет потом", "нет позже", "попозже"]

    public static func parse(_ text: String) -> SummaryAnswer? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: ",", with: "")
        if yesWords.contains(t) { return .yes }
        if laterWords.contains(t) { return .later }
        return nil
    }
}

/// «Вера, дай сводку» — the summary on demand, in any mode, without Hermes: the reports not heard yet, or — when all
/// are heard — the day's ones again. The whole rest of the phrase after «Вера» is one of the table's (as `MacAction`).
public enum SummaryRequest {
    public static let phrases = ["дай сводку", "сводку", "сводка", "расскажи сводку", "повтори сводку", "что в сводке",
                                 "сводку дай", "давай сводку"]

    public static func parse(_ text: String) -> Bool {
        let w = MacAction.words(text)
        guard w.first == "вера", w.count > 1 else { return false }
        return phrases.contains(w.dropFirst().joined(separator: " "))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
