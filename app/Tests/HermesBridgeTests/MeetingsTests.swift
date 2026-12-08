import Foundation
import Testing
@testable import HermesBridge

@Suite struct MeetingsTests {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 7 * 3600)!; return c }()
    func at(_ h: Int, _ m: Int = 0, day: Int = 3) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    @Test func phasesAndCountdown() {
        let m = Meeting(start: at(16), end: at(16, 30), title: "Созвон", place: nil, url: nil)
        #expect(m.phase(at(13, 45)) == .later(minutes: 135))
        #expect(Meeting.countdown(m.phase(at(13, 45))) == "через 2 ч 15 мин")
        #expect(m.phase(at(15, 40)) == .soon(minutes: 20))
        #expect(Meeting.countdown(m.phase(at(16, 10))) == "идёт · ещё 20 мин")
        #expect(m.phase(at(16, 30)) == .over)
        // Without an end — half an hour.
        #expect(Meeting(start: at(16), end: nil, title: "x", place: nil, url: nil).phase(at(16, 29)) == .now(left: 1))
    }

    @Test func onlyTodayOnceEach() {
        let a = Meeting(start: at(16), end: at(16, 30), title: "Созвон", place: nil, url: nil)
        let late = Meeting(start: at(23, 50, day: 2), end: at(0, 40), title: "Ночной", place: nil, url: nil)
        let tomorrow = Meeting(start: at(10, day: 4), end: nil, title: "Завтра", place: nil, url: nil)
        let early = Meeting(start: at(8), end: at(8, 30), title: "Утро", place: nil, url: nil)
        let shown = Meeting.today([a, tomorrow, a, late, early], now: at(0, 20), calendar: cal)
        #expect(shown.map(\.title) == ["Ночной", "Утро", "Созвон"])
    }
}
