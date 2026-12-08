import Foundation

/// The owner's meetings of the day (docs/cases.md, field `today` of a case — the morning brief writes them): when,
/// what, where. Pure mechanics for the board: which are today, which is next, how bright each is now.
public struct Meeting: Hashable, Sendable {
    public let start: Date
    public let end: Date?
    public let title: String
    public let place: String?
    public let url: URL?

    public init(start: Date, end: Date?, title: String, place: String?, url: URL?) {
        self.start = start; self.end = end; self.title = title; self.place = place; self.url = url
    }

    /// Without an end a meeting counts as half an hour: long enough to stay lit while it goes on.
    public var finish: Date { end ?? start.addingTimeInterval(30 * 60) }

    public enum Phase: Equatable, Sendable {
        case later(minutes: Int)   // more than `soon` ahead
        case soon(minutes: Int)    // within `soon` — get ready
        case now(left: Int)        // going on, minutes left
        case over
    }

    public static let soonMinutes = 30

    public func phase(_ now: Date) -> Phase {
        if now >= finish { return .over }
        if now >= start { return .now(left: max(1, Int((finish.timeIntervalSince(now) / 60).rounded(.up)))) }
        let m = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        return m <= Self.soonMinutes ? .soon(minutes: m) : .later(minutes: m)
    }

    /// «через 2 ч 15 мин», «через 5 мин», «идёт · ещё 20 мин», «прошла».
    public static func countdown(_ p: Phase) -> String {
        func span(_ m: Int) -> String { m < 60 ? "\(m) мин" : m % 60 == 0 ? "\(m / 60) ч" : "\(m / 60) ч \(m % 60) мин" }
        switch p {
        case .later(let m), .soon(let m): return "через " + span(m)
        case .now(let left): return "идёт · ещё " + span(left)
        case .over: return "прошла"
        }
    }

    /// The day's meetings to show: today's (local calendar day) and any still going on, one of each (several cases may
    /// carry the same), in time order.
    public static func today(_ all: [Meeting], now: Date, calendar: Calendar = .current) -> [Meeting] {
        var seen = Set<String>()
        return all.filter { calendar.isDate($0.start, inSameDayAs: now) || ($0.start <= now && now < $0.finish) }
            .sorted { $0.start < $1.start }
            .filter { seen.insert("\($0.start.timeIntervalSince1970)|\($0.title)").inserted }
    }
}
