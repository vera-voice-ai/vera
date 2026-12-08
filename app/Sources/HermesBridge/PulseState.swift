import Foundation

/// Vera's observation in one place: the vera-pulse journal as it comes in, the summary built from it and the main
/// conversation's turns laid out in time (journal lines plus what the ears, the adapter and the mouth report).
/// The board's «Пульс» draws all three; nothing here acts — it only watches.
public struct PulseState: Sendable {
    /// The last journal lines (newest last).
    public private(set) var events: [PulseEvent] = []
    public private(set) var stats = PulseStats()
    public var turns = TurnRecorder()
    /// The last 10 requests to Hermes from every channel, one per Hermes turn.
    public private(set) var requests = RequestLog()
    public static let keep = 4000

    public init() {}

    /// The same summary for today only (from local midnight): the board's headline counts one day, as «Мозг» does.
    public func statsToday(now: Date = Date(), calendar: Calendar = .current) -> PulseStats {
        let since = calendar.startOfDay(for: now).timeIntervalSince1970
        var s = PulseStats()
        for e in events where e.ts >= since { s.apply(e) }
        return s
    }

    public mutating func take(_ batch: [PulseEvent]) {
        for e in batch { stats.apply(e); turns.pulse(e); requests.apply(e) }
        events.append(contentsOf: batch)
        if events.count > Self.keep { events.removeFirst(events.count - Self.keep) }
    }

    /// One turn for «Ход»: a MacBook turn the recorder laid out (phrase, text, voice too), or any session's turn from
    /// the journal alone.
    public struct ShownTurn: Sendable, Identifiable {
        public var id: UUID { trace.id }
        public let trace: TurnTrace
        public let session: String?
        public let platform: String?
        /// `RequestLog.Request.status` for a journal turn; nil for a recorded one or while it runs.
        public let status: String?
        /// A journal turn that is Hermes' own work right after an answer (`RequestLog.Request.afterAnswer`).
        public var afterAnswer = false
        public var recorded: Bool
    }

    /// The last turns of every session, oldest first, the newest — in progress or not — last: the recorder's
    /// MacBook turns, and the journal's turns of all the others (a MacBook turn the recorder already has is not repeated).
    public var shownTurns: [ShownTurn] {
        let traces = turns.recent + (turns.current.map { [$0] } ?? [])
        var out = traces.map { ShownTurn(trace: $0, session: turns.session, platform: nil, status: nil, recorded: true) }
        for r in requests.requests {
            if let m = turns.session, r.session == m,
               traces.contains(where: { $0.start <= r.lastAt + 1 && $0.end >= r.start - 15 }) { continue }
            var shown = ShownTurn(trace: TurnTrace(request: r), session: r.session, platform: r.platform, status: r.status, recorded: false)
            shown.afterAnswer = r.afterAnswer
            out.append(shown)
        }
        return out.sorted { $0.trace.start < $1.trace.start }
    }
}
