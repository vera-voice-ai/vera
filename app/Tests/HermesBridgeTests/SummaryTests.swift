import Foundation
import Testing
@testable import HermesBridge

@Suite struct SummaryTests {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Bangkok")!; return c }()

    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func dayTurnsAtFourAndNightIsElevenToFive() {
        #expect(VeraDay.key(at(2, 3, 59), calendar: cal) == "2026-12-01")
        #expect(VeraDay.key(at(2, 4), calendar: cal) == "2026-12-02")
        #expect(VeraDay.isNight(at(1, 23), calendar: cal))
        #expect(VeraDay.isNight(at(2, 4, 30), calendar: cal))
        #expect(!VeraDay.isNight(at(2, 5), calendar: cal))
        #expect(VeraDay.slot(at(2, 2), calendar: cal) == nil)
        #expect(VeraDay.slot(at(2, 9), calendar: cal) == .day)
        #expect(VeraDay.slot(at(2, 18), calendar: cal) == .evening)
    }

    @Test func oneOfferInTheDayOneInTheEvening() {
        var o = SummaryOffers()
        #expect(o.canOffer(at: at(1, 9), calendar: cal))
        o.mark(at: at(1, 9), calendar: cal)
        #expect(!o.canOffer(at: at(1, 14), calendar: cal))
        #expect(o.canOffer(at: at(1, 19), calendar: cal))
        o.mark(at: at(1, 19), calendar: cal)
        #expect(!o.canOffer(at: at(1, 22), calendar: cal))
        #expect(!o.canOffer(at: at(2, 1), calendar: cal))   // night
        #expect(o.canOffer(at: at(2, 6), calendar: cal))    // a new day
    }

    @Test func freshOfferAndTell() {
        let now = at(1, 9)
        func r(_ c: String, _ t: Date?, important: Bool = false, heard: Bool = false) -> SummaryReport {
            SummaryReport(caseId: c, caseTitle: c.capitalized, id: "1", at: t, say: "\(c) сказал", important: important, heard: heard)
        }
        let list = SummaryPlan.fresh([r("скаут", at(1, 2)), r("утро", at(1, 8), important: true), r("старое", at(0, 8)),
                                      r("слышал", at(1, 7), heard: true), r("дневник", at(1, 8, 30)), r("hh", at(1, 8, 40))], now: now)
        #expect(list.map(\.caseId) == ["утро", "скаут", "дневник", "hh"])
        #expect(SummaryPlan.offer(Array(list.prefix(2)), owner: "Мария") == "Мария, есть сводка: утро и скаут. Рассказать?")
        let told = SummaryPlan.tell(list, asks: 2)
        #expect(told.said.map(\.caseId) == ["утро", "скаут", "дневник"])
        #expect(told.lines == ["утро сказал.", "скаут сказал.", "дневник сказал.", "Ещё 1 отчёт и 2 вопроса ждут ответа — в Делах."])
        #expect(SummaryPlan.tell([], asks: 0).lines.isEmpty)
    }

    @Test func statusLine() {
        func line(_ now: Date, fresh: Int = 2, offers: SummaryOffers = .init(), here: Bool = true, idle: TimeInterval = 5,
                  busy: Bool = false, last: (Date, String)? = nil, mic: Bool = true) -> String {
            SummaryStatus.line(.init(now: now, fresh: fresh, offers: offers, here: here, idle: idle, busy: busy, asking: false,
                                     telling: false, last: last.map { ($0.0, $0.1) }, micOn: mic), away: 900, calendar: cal)
        }
        #expect(line(at(2, 1)) == "ночь 23–05 — сводку не предлагаю")
        #expect(line(at(1, 9), fresh: 0) == "новых отчётов нет")
        var used = SummaryOffers(); used.mark(at: at(1, 9, 12), calendar: cal)
        #expect(line(at(1, 10), offers: used, last: (at(1, 9, 12), "потом")) == "уже спрашивала (09:12 — потом) · снова — вечером, с 18:00")
        #expect(line(at(1, 10), here: false, idle: 1500) == "отошёл 25 мин — предложу, когда сядешь за Мак")
        #expect(line(at(1, 10), busy: true) == "предложу, когда Вера освободится")
        #expect(line(at(1, 10), mic: false) == "микрофон выключен — молчу; предложу, когда включишь слушание")
    }

    @Test func answers() {
        #expect(SummaryRequest.parse("Вера, дай сводку."))
        #expect(SummaryRequest.parse("вера повтори сводку"))
        #expect(!SummaryRequest.parse("дай сводку"))
        #expect(!SummaryRequest.parse("Вера, дай сводку по погоде"))
        #expect(SummaryAnswer.parse("Да.") == .yes)
        #expect(SummaryAnswer.parse("расскажи") == .yes)
        #expect(SummaryAnswer.parse("Нет, потом") == .later)
        #expect(SummaryAnswer.parse("позже") == .later)
        #expect(SummaryAnswer.parse("включи музыку") == nil)
    }
}
