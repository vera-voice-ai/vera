import Foundation
import Testing
@testable import HermesBridge

@Suite struct RequestLogTests {
    typealias E = PulseEvent

    @Test func overlappingTurnsKeepTheirOwnCallsAndOutcomes() {
        var log = RequestLog()
        for e in [
            E(ts: 1, kind: "session.open", session: "mac", platform: "desktop"),
            E(ts: 2, kind: "session.open", session: "tg", platform: "telegram"),
            E(ts: 10, kind: "llm.start", session: "mac", turn: "m1", callId: "a", model: "muse"),
            E(ts: 11, kind: "llm.start", session: "tg", turn: "t1", callId: "b", model: "muse"),
            E(ts: 12, kind: "tool.start", session: "mac", turn: "m1", callId: "c", name: "terminal"),
            E(ts: 13, kind: "llm.end", session: "tg", turn: "t1", callId: "b", status: "ok", tokensOut: 40),
            E(ts: 13.5, kind: "session.end", session: "tg", turn: "t1", status: "ok"),
            E(ts: 14, kind: "tool.end", session: "mac", turn: "m1", callId: "c", status: "ok"),
        ] { log.apply(e) }
        let r = log.requests
        #expect(r.map(\.id) == ["m1", "t1"])
        #expect(r[0].platform == "desktop" && r[0].running)          // the first one still runs…
        #expect(r[1].platform == "telegram" && r[1].status == "ok")   // …while the second already answered
        #expect(r[1].end == 13.5 && r[1].tokensOut == 40)
        #expect(r[0].steps.map(\.kind) == [.model, .tool] && r[0].steps[1].end == 14 && r[0].steps[0].end == nil)
        log.apply(E(ts: 20, kind: "llm.error", session: "mac", turn: "m1", callId: "a", status: "error"))
        log.apply(E(ts: 20.1, kind: "session.end", session: "mac", turn: "m1", status: "failed"))
        #expect(log.requests[0].status == "failed" && log.requests[0].steps[0].failed)
    }

    @Test func aGatewayRestartEndsWhatTheOldGatewayRan() {
        var log = RequestLog()
        var stats = PulseStats()
        for e in [
            E(ts: 1, kind: "session.open", session: "tg", platform: "telegram", pid: 100),
            E(ts: 2, kind: "session.open", session: "c", platform: "cli", pid: 300),
            E(ts: 10, kind: "llm.start", session: "tg", turn: "t1", callId: "a", pid: 100),
            E(ts: 11, kind: "llm.start", session: "c", turn: "c1", callId: "b", pid: 300),
            E(ts: 12, kind: "llm.start", session: "old", turn: "o1", callId: "d"),   // a line from before the pid
            E(ts: 50, kind: "process.start", name: "gateway", pid: 200),
        ] { log.apply(e); stats.apply(e) }
        let t1 = log.requests.first { $0.id == "t1" }
        #expect(t1?.status == "restart" && t1?.end == 10 && t1?.steps.first?.end == 10)
        #expect(log.requests.first { $0.id == "o1" }?.status == "restart")
        #expect(log.requests.first { $0.id == "c1" }?.running == true)   // a CLI run of its own goes on
        #expect(stats.running.values.map(\.session) == ["c"])
    }

    @Test func aTurnWithoutAnEndIsCutWhenItsSessionGoesOn() {
        var log = RequestLog()
        log.apply(E(ts: 10, kind: "llm.start", session: "s", turn: "t1", callId: "a"))
        log.apply(E(ts: 12, kind: "llm.end", session: "s", turn: "t1", callId: "a", status: "ok"))
        log.apply(E(ts: 11, kind: "llm.start", session: "other", turn: "o1", callId: "b"))
        log.apply(E(ts: 300, kind: "llm.start", session: "s", turn: "t2", callId: "c"))
        #expect(log.requests.first { $0.id == "t1" }?.status == "cut" && log.requests.first { $0.id == "t1" }?.end == 12)
        #expect(log.requests.first { $0.id == "o1" }?.running == true)   // another session's turn is not touched
        #expect(log.requests.first { $0.id == "t2" }?.running == true)
    }

    /// Hermes' work right after an answer (its background review) has no end line: not a cut request.
    @Test func aTurnRightAfterAnAnswerIsMarked() {
        var log = RequestLog()
        for e in [
            E(ts: 10, kind: "llm.start", session: "tg", turn: "t1", callId: "a"),
            E(ts: 20, kind: "session.end", session: "tg", turn: "t1", status: "ok"),
            E(ts: 23, kind: "llm.start", session: "tg", turn: "t2", callId: "b"),
            E(ts: 30, kind: "llm.end", session: "tg", turn: "t2", callId: "b", status: "ok"),
            E(ts: 500, kind: "llm.start", session: "tg", turn: "t3", callId: "c"),
        ] { log.apply(e) }
        #expect(log.requests.map(\.afterAnswer) == [false, true, false])
        #expect(log.requests[1].status == "cut")
    }

    @Test func keepsTheLastTenAndIgnoresLinesWithoutATurn() {
        var log = RequestLog()
        log.apply(E(ts: 0, kind: "session.open", session: "s"))
        for i in 0..<14 {
            log.apply(E(ts: Double(i * 10), kind: "llm.start", session: "s", turn: "t\(i)", callId: "c\(i)"))
            log.apply(E(ts: Double(i * 10 + 2), kind: "session.end", session: "s", turn: "t\(i)", status: i == 5 ? "interrupted" : "ok"))
        }
        #expect(log.requests.count == RequestLog.keep)
        #expect(log.requests.first?.id == "t4" && log.requests.last?.id == "t13")
        #expect(log.requests.first { $0.id == "t5" }?.status == "interrupted")
        // a late end of a turn that already left the window does not come back
        log.apply(E(ts: 999, kind: "session.end", session: "s", turn: "t0", status: "ok"))
        #expect(!log.requests.contains { $0.id == "t0" })
    }

    @Test func theTurnShownIsTheLastOfAnySession() {
        var pulse = PulseState()
        pulse.turns.session = "mac"
        pulse.turns.submitted(at: 10, ack: 10.1)
        pulse.take([E(ts: 10.2, kind: "llm.start", session: "mac", turn: "m1", callId: "a"),
                    E(ts: 12, kind: "llm.end", session: "mac", turn: "m1", callId: "a", status: "ok")])
        pulse.turns.messageCompleted(at: 12, voicePending: false)
        // the MacBook turn is the recorder's own, not repeated from the journal
        #expect(pulse.shownTurns.count == 1 && pulse.shownTurns[0].recorded)
        pulse.take([E(ts: 50, kind: "session.open", session: "tg", platform: "telegram"),
                    E(ts: 51, kind: "llm.start", session: "tg", turn: "t1", callId: "b"),
                    E(ts: 53, kind: "llm.end", session: "tg", turn: "t1", callId: "b", status: "ok"),
                    E(ts: 53.5, kind: "tool.start", session: "tg", turn: "t1", callId: "c", name: "web_search")])
        let last = pulse.shownTurns.last!
        #expect(!last.recorded && last.platform == "telegram" && !last.trace.done)
        #expect(last.trace.steps.map(\.lane) == [.model, .tool] && last.trace.start == 51)
        let id = last.id
        pulse.take([E(ts: 55, kind: "tool.end", session: "tg", turn: "t1", callId: "c", status: "ok"),
                    E(ts: 56, kind: "session.end", session: "tg", turn: "t1", status: "ok")])
        let done = pulse.shownTurns.last!
        #expect(done.id == id && done.trace.done && done.trace.end == 56 && done.status == "ok")
    }
}
