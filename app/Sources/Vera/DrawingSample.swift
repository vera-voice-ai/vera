import Foundation
import HermesBridge

/// Only for `--snapshot-flows` (a drawing check, never a normal run): one sample turn and a few seconds of sound,
/// so every lane and wave can be seen drawn. Real data never mixes with it — the snapshot process exits right after.
@MainActor enum DrawingSample {
    static func fill(board: BoardModel, voice: VoiceModel) {
        let now = Date().timeIntervalSince1970
        let t0 = now - 8
        var r = TurnRecorder(); r.session = "sample"
        r.phrase(start: t0, end: t0 + 2.1, decodeMs: 59)
        r.submitted(at: t0 + 2.2, ack: t0 + 2.24)
        func p(_ ts: Double, _ k: String, _ id: String, _ n: String? = nil) {
            r.pulse(PulseEvent(ts: ts, kind: k, session: "sample", callId: id, name: n, status: "ok"))
        }
        p(t0 + 2.3, "llm.start", "a"); p(t0 + 3.9, "llm.end", "a")
        p(t0 + 3.92, "tool.start", "t", "read_file"); p(t0 + 3.98, "tool.end", "t", "read_file")
        p(t0 + 4.0, "llm.start", "b")
        r.messageStarted(at: t0 + 4.4)
        p(t0 + 5.2, "llm.end", "b")
        r.voiceStarted(at: t0 + 4.8)
        r.messageCompleted(at: t0 + 5.2, voicePending: true)
        r.voiceIdle(at: t0 + 7.6)
        board.pulse.turns = r
        // Two turns of other channels, from the journal alone: a cron job and the newest — Telegram — with long tool
        // names, so «Ход» and the requests' right column can be seen drawn.
        typealias E = PulseEvent
        board.pulse.take([
            E(ts: t0 - 30, kind: "session.open", session: "cron-s", platform: "cron"),
            E(ts: t0 - 29, kind: "llm.start", session: "cron-s", turn: "c1", callId: "c"),
            E(ts: t0 - 25, kind: "llm.end", session: "cron-s", turn: "c1", callId: "c", status: "ok"),
            E(ts: t0 - 24.8, kind: "session.end", session: "cron-s", turn: "c1", status: "ok"),
            E(ts: now - 6, kind: "session.open", session: "tg-s", platform: "telegram"),
            E(ts: now - 6, kind: "llm.start", session: "tg-s", turn: "g1", callId: "d"),
            E(ts: now - 4.5, kind: "llm.end", session: "tg-s", turn: "g1", callId: "d", status: "ok"),
            E(ts: now - 4.4, kind: "tool.start", session: "tg-s", turn: "g1", callId: "e", name: "browser_navigate"),
            E(ts: now - 3.1, kind: "tool.end", session: "tg-s", turn: "g1", callId: "e", status: "ok"),
            E(ts: now - 3.0, kind: "tool.start", session: "tg-s", turn: "g1", callId: "f", name: "browser_snapshot_accessibility"),
            E(ts: now - 2.2, kind: "tool.end", session: "tg-s", turn: "g1", callId: "f", status: "ok"),
            E(ts: now - 2.1, kind: "llm.start", session: "tg-s", turn: "g1", callId: "h"),
            E(ts: now - 0.6, kind: "llm.end", session: "tg-s", turn: "g1", callId: "h", status: "ok"),
            E(ts: now - 0.5, kind: "session.end", session: "tg-s", turn: "g1", status: "interrupted"),
        ])
        voice.drawingSample(now: now)
    }
}
