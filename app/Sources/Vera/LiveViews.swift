import SwiftUI
import HermesBridge
import VeraEars

/// A spectrogram over the last seconds (0–8 kHz, low at the bottom), brighter where louder — as in Vera 2. Three of them
/// on the board: what the microphone heard, what is left after the echo canceller (what the ears take), and what Vera's
/// player plays — side by side they show how much of her music got into the microphone and how much was taken out.
/// Only what really sounded. A label on the left, a pink line at the bottom where the VAD heard speech (if given).
struct Spectrogram: View {
    let label: String
    let columns: () -> [(t: Double, bands: [Float])]
    var speech: () -> [Double] = { [] }
    let live: Bool
    var empty = "тихо"
    var scale = true
    var window: Double = 5
    var tick: Int = 0
    /// While live: its own 30 frames a second (something is heard or plays), or — over the room's quiet — a frame
    /// per piece of sound the microphone brings (`tick`, ten a second): the microphone stays open all day for
    /// «Вера», and a timeline of its own beside the ticks made two passes over the whole board instead of one.
    var smooth = true

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(label).font(.mono(6.5, .bold)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if scale { Text("8к · 0").font(.mono(6)).foregroundStyle(.white.opacity(0.3)).fixedSize() }
            }
            .frame(width: 44, alignment: .trailing)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !live || !smooth)) { ctx in
                let _ = tick
                Canvas { g, size in
                    let now = (smooth ? ctx.date : Date()).timeIntervalSince1970
                    let marks = speech()
                    let h = size.height - (marks.isEmpty ? 0 : 3)
                    for f in [0.25, 0.5, 0.75] {
                        g.fill(Path(CGRect(x: size.width * f, y: 0, width: 0.6, height: h)), with: .color(.white.opacity(0.06)))
                    }
                    let colW = max(1, size.width * 0.02 / window) + 0.6
                    let bandH = h / CGFloat(Spectrum.bands)
                    let cols = columns()
                    for c in cols where now - c.t <= window && c.bands.count == Spectrum.bands {
                        let x = size.width * CGFloat(1 - (now - c.t) / window)
                        for (b, db) in c.bands.enumerated() {
                            // A narrow dB window and a gamma below one lift quiet speech out of the dark.
                            let strength = pow(CGFloat(max(0, min(1, (db + 80) / 62))), 0.7)
                            guard strength > 0.04 else { continue }
                            g.fill(Path(CGRect(x: x - colW, y: h - CGFloat(b + 1) * bandH, width: colW, height: bandH + 0.4)),
                                   with: .color(Color(red: 0.55 + 0.45 * strength, green: 0.06 + 0.27 * strength,
                                                      blue: 0.35 + 0.30 * strength, opacity: 0.25 + 0.75 * strength)))
                        }
                    }
                    for t in marks where now - t <= window {
                        let x = size.width * CGFloat(1 - (now - t) / window)
                        g.fill(Path(CGRect(x: x - colW, y: size.height - 2.5, width: colW, height: 2.5)), with: .color(Theme.human.opacity(0.85)))
                    }
                    if cols.isEmpty || !live && cols.allSatisfy({ now - $0.t > window }) {
                        g.draw(Text(empty).font(.mono(7.5)).foregroundStyle(.white.opacity(0.35)), at: CGPoint(x: size.width / 2, y: h / 2))
                    }
                }
            }
            .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.06), lineWidth: 1))
        }
    }
}

/// The microphone's two spectrograms, one over the other: what it heard, and what is left after Vera's music was
/// taken out (what the ears take — the VAD's speech marked under it).
struct MicSpectrogram: View {
    let voice: VoiceModel

    var body: some View {
        let _ = voice.liveTick
        // Smooth while the VAD hears speech or Vera's music plays into the microphone; the quiet room — by its ticks.
        let smooth = voice.hearing || voice.music.playing
        VStack(spacing: 3) {
            Spectrogram(label: "СЛЫШИТ", columns: { SpectrumTrace.heard.recent(5.5).map { ($0.t, $0.bands) } },
                        live: voice.listening, empty: voice.listening ? "тихо" : "микрофон выключен", tick: voice.liveTick, smooth: smooth)
            Spectrogram(label: "ПОСЛЕ ЭХА", columns: { voice.specTrace.map { ($0.t, $0.bands) } },
                        speech: { voice.micTrace.filter(\.speech).map(\.t) },
                        live: voice.listening, empty: voice.listening ? "тихо" : "микрофон выключен", scale: false, tick: voice.liveTick, smooth: smooth)
        }
        .help("Микрофон, 0–8 кГц за последние 5 с. Сверху — что он слышит; снизу — что осталось после того, как из него вычли музыку Веры (это слышат уши; розовая черта — VAD слышит речь). Что играет сама Вера — спектрограмма у «Музыки»")
    }
}

/// Which channel a Hermes session is, as the board names and colours it: the MacBook's and the iPhone's pinned
/// sessions by id, the others by their platform in the journal.
enum SessionChannel {
    static func of(session: String?, platform: String?, main: String?, phone: String?) -> (String, Color) {
        if let s = session, s == main { return ("MacBook", Theme.vera) }
        if let s = session, s == phone { return ("iPhone", Theme.session) }
        switch platform {
        case "telegram": return ("Telegram", Theme.hermes)
        case "cron": return ("cron", Theme.config)
        case let p? where !p.isEmpty: return (p, .white.opacity(0.6))
        default: return ("сессия", .white.opacity(0.6))
        }
    }
}

/// «Ход»: the last turn of Hermes in any session as lanes in time, and the last turns as small bars to pick from.
/// A MacBook turn comes from `TurnRecorder` (phrase, gateway, model, tools, text, voice); a turn of any other
/// channel — the iPhone, Telegram, cron — from the vera-pulse journal alone (model and tools). Real timestamps only.
struct TurnStrip: View {
    let model: BoardModel
    var mainSession: String?
    var phoneSession: String?
    /// Inside «Пульс»: no frame of its own.
    var framed = true
    @State private var picked: UUID?

    private static let lanes: [(TurnTrace.Lane, String, Color)] = [
        (.phrase, "фраза", Theme.human), (.gateway, "шлюз", Theme.gateway), (.model, "модель", Theme.llm),
        (.tool, "руки", Theme.toolCall), (.text, "текст", Theme.session), (.voice, "голос", Theme.ok),
    ]

    var body: some View {
        let all = model.pulse.shownTurns
        let shown = all.last { $0.id == picked } ?? all.last
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("ХОД").font(.mono(9, .bold)).tracking(1.2).foregroundStyle(Theme.llm)
                Text("куда уходит время").font(.mono(9)).foregroundStyle(.white.opacity(0.45)).fixedSize()
                Spacer(minLength: 8)
                if let shown {
                    let (name, color) = channel(shown)
                    Text(name).font(.mono(9, .semibold)).foregroundStyle(color).fixedSize()
                    Text(summary(shown)).font(.mono(9)).foregroundStyle(Theme.llm.opacity(0.9)).lineLimit(1).truncationMode(.tail)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: shown?.trace.done ?? true)) { ctx in
                    Canvas { g, size in draw(shown?.trace, in: g, size: size, now: ctx.date.timeIntervalSince1970) }
                }

            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func channel(_ t: PulseState.ShownTurn) -> (String, Color) {
        if t.recorded { return ("MacBook", Theme.vera) }   // the recorder follows only the MacBook's session
        return SessionChannel.of(session: t.session, platform: t.platform, main: mainSession, phone: phoneSession)
    }

    private func summary(_ s: PulseState.ShownTurn) -> String {
        let t = s.trace
        var parts = [Format.sec(t.total)]
        if s.recorded { parts.insert(t.spoken ? "голосом" : "текстом", at: 0) }
        if let f = t.toFirstWord { parts.append("до первого слова \(Format.sec(f))") }
        let models = t.steps.filter { $0.lane == .model }
        if !models.isEmpty { parts.append("модель \(models.count) × \(Format.sec(models.compactMap(\.seconds).reduce(0, +) / Double(models.count)))") }
        let tools = t.steps.filter { $0.lane == .tool }.count
        if tools > 0 { parts.append("инструментов \(tools)") }
        if !t.done { parts.append("идёт") }
        switch s.status {
        case "interrupted": parts.append("прерван")
        case "failed": parts.append("ошибка")
        case "cut": parts.append(s.afterAnswer ? "фон после ответа" : "конец не записан")
        case "restart": parts.append("прерван перезапуском ядра")
        default: break
        }
        parts.append(Format.ago(t.end, now: Date()))
        return parts.joined(separator: " · ")
    }

    private func draw(_ trace: TurnTrace?, in g: GraphicsContext, size: CGSize, now: Double) {
        let labelW: CGFloat = 46
        let rowH = (size.height - 14) / CGFloat(Self.lanes.count)
        for (i, (_, name, color)) in Self.lanes.enumerated() {
            g.draw(Text(name).font(.mono(8.5)).foregroundStyle(color.opacity(0.85)),
                   at: CGPoint(x: 2, y: CGFloat(i) * rowH + rowH / 2), anchor: .leading)
        }
        guard let t = trace, t.total > 0 || !t.steps.isEmpty else {
            g.draw(Text("ходов Hermes ещё не было").font(.mono(9)).foregroundStyle(.white.opacity(0.4)),
                   at: CGPoint(x: labelW + (size.width - labelW) / 2, y: size.height / 2))
            return
        }
        let start = t.start
        let end = t.done ? t.end : max(t.end, now)
        let span = max(2, end - start)
        let w = size.width - labelW - 34
        // second ticks
        let tick = [1.0, 2, 5, 10, 30, 60, 120, 300, 600].first { span / $0 <= 10 } ?? 600
        var s = 0.0
        while s <= span {
            let x = labelW + CGFloat(s / span) * w
            g.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height - 12)), with: .color(.white.opacity(0.07)))
            g.draw(Text(s == 0 ? "0" : Format.sec(s)).font(.mono(7.5)).foregroundStyle(.white.opacity(0.35)), at: CGPoint(x: x, y: size.height - 5))
            s += tick
        }
        // the whole turn, faint, across the model and tool lanes: from its first line to its end
        if !t.steps.contains(where: { $0.lane == .phrase || $0.lane == .gateway }) {
            let x0 = labelW, x1 = labelW + CGFloat((end - start) / span) * w
            let y0 = 2 * rowH + 1
            g.fill(Path(roundedRect: CGRect(x: x0, y: y0, width: max(2, x1 - x0), height: 2 * rowH - 2), cornerRadius: 3),
                   with: .color(Theme.llm.opacity(0.06)))
        }
        // Where each lane's last label ends: a label that would run into it is left out (the bar stays).
        var labelEnd = [CGFloat](repeating: 0, count: Self.lanes.count)
        for step in t.steps.sorted(by: { $0.start < $1.start }) {
            guard let row = Self.lanes.firstIndex(where: { $0.0 == step.lane }) else { continue }
            let color = step.failed ? Theme.bad : Self.lanes[row].2
            let a = step.start - start, b = (step.end ?? now) - start
            let x = labelW + CGFloat(a / span) * w
            let bw = max(2, CGFloat((b - a) / span) * w)
            let y = CGFloat(row) * rowH + 2
            let rect = CGRect(x: x, y: y, width: bw, height: rowH - 4)
            g.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(color.opacity(step.end == nil ? 0.45 : 0.85)))
            let label = step.lane == .tool ? "\(step.name) \(Format.sec(b - a))" : Format.sec(b - a)
            let text = Text(label).font(.mono(7.5)).foregroundStyle(.white.opacity(0.85))
            let labelW = CGFloat(label.count) * 4.7
            if bw > labelW + 6, x + 4 >= labelEnd[row] {
                g.draw(text.foregroundStyle(.black.opacity(0.8)), at: CGPoint(x: x + 4, y: y + (rowH - 4) / 2), anchor: .leading)
                labelEnd[row] = x + 4 + labelW + 4
            } else if x + bw + 3 >= labelEnd[row], x + bw + 3 + labelW < size.width {
                g.draw(text, at: CGPoint(x: x + bw + 3, y: y + (rowH - 4) / 2), anchor: .leading)
                labelEnd[row] = x + bw + 3 + labelW + 4
            }
        }
    }

}

/// «Запросы» — the last 10 requests to Hermes from every channel, one row each on one time axis, so overlapping turns
/// show as overlapping bars: the first one's answer arriving while the next one still runs. Each row: the channel, when,
/// its model (yellow) and tool (orange) calls from the vera-pulse journal, for the MacBook also the phrase (pink) and
/// the spoken answer (green) from the turn recorder, and how it ended. Only real data; no row — no request yet.
struct RequestsStrip: View {
    let model: BoardModel
    var mainSession: String?
    var phoneSession: String?

    var body: some View {
        let reqs = model.pulse.requests.requests
        let running = reqs.contains(where: \.running)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("ЗАПРОСЫ").font(.mono(9, .bold)).tracking(1.2).foregroundStyle(Theme.llm)
                Text("последние \(RequestLog.keep) · все каналы · полосы на одной оси времени — видно, что идёт одновременно")
                    .font(.mono(9)).foregroundStyle(.white.opacity(0.45)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                legendDot("фраза", Theme.human); legendDot("модель", Theme.llm); legendDot("руки", Theme.toolCall); legendDot("голос", Theme.ok)
            }
            if reqs.isEmpty {
                Text("запросов ещё не было: скажи или напиши что-нибудь — или напиши боту в Telegram")
                    .font(.mono(9)).foregroundStyle(.white.opacity(0.4)).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TimelineView(.every(running ? 0.5 : 30)) { ctx in
                    Canvas { g, size in draw(Array(reqs.reversed()), in: g, size: size, now: ctx.date.timeIntervalSince1970) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func legendDot(_ s: String, _ c: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 6); Text(s).font(.mono(8)).foregroundStyle(.white.opacity(0.5)) }.fixedSize()
    }

    private func channel(_ r: RequestLog.Request) -> (String, Color) {
        SessionChannel.of(session: r.session, platform: r.platform, main: mainSession, phone: phoneSession)
    }

    /// Canvas text is not truncated by itself: a mono line cut to what fits `width` (a character is ~0.6 of the size).
    private static func fit(_ s: String, _ width: CGFloat, size: CGFloat) -> String {
        let n = max(1, Int(width / (size * 0.62)))
        return s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }

    private func outcome(_ r: RequestLog.Request, now: Double) -> (String, Color) {
        if r.running { return ("идёт · \(Format.sec(now - r.start))", Theme.llm) }
        let d = Format.sec((r.end ?? r.lastAt) - r.start)
        switch r.status {
        case "interrupted": return ("прерван · \(d)", Theme.warn)
        case "failed": return ("ошибка · \(d)", Theme.bad)
        case "cut": return r.afterAnswer ? ("фон после ответа · \(d)", .white.opacity(0.5)) : ("конец не записан · \(d)", .white.opacity(0.5))
        case "restart": return ("прерван перезапуском ядра · \(d)", Theme.warn)
        default: return ("ответ ✓ · \(d)", Theme.ok)
        }
    }

    /// Newest on top. Left: channel and time; middle: the bars on a shared axis; right: how it ended.
    private func draw(_ reqs: [RequestLog.Request], in g: GraphicsContext, size: CGSize, now: Double) {
        let left: CGFloat = 150, right: CGFloat = 170
        let rowH = min(26, (size.height - 16) / CGFloat(RequestLog.keep))
        let traces = model.pulse.turns.recent + (model.pulse.turns.current.map { [$0] } ?? [])
        let t0 = reqs.map(\.start).min() ?? now
        let t1 = max(reqs.map { $0.running ? now : $0.lastAt }.max() ?? now,
                     traces.filter { $0.end >= t0 }.map(\.end).max() ?? 0)
        let pad = max(1, (t1 - t0) * 0.03)
        let a = t0 - pad, b = t1 + pad
        let w = size.width - left - right
        func x(_ t: Double) -> CGFloat { left + CGFloat((t - a) / (b - a)) * w }
        // time ticks
        let span = b - a
        let step = [1.0, 2, 5, 10, 30, 60, 120, 300, 600, 1800, 3600, 7200].first { span / $0 <= 8 } ?? 7200
        var tk = (a / step).rounded(.up) * step
        while tk <= b {
            g.fill(Path(CGRect(x: x(tk), y: 0, width: 0.5, height: CGFloat(reqs.count) * rowH)), with: .color(.white.opacity(0.06)))
            // Seconds only where the step is under a minute: «13:00:00» says nothing more than «13:00».
            let tick = Date(timeIntervalSince1970: tk)
            g.draw(Text(step < 60 ? tick.formatted(.dateTime.hour().minute().second()) : tick.formatted(.dateTime.hour().minute())).font(.mono(7)).foregroundStyle(.white.opacity(0.3)),
                   at: CGPoint(x: x(tk), y: CGFloat(reqs.count) * rowH + 7))
            tk += step
        }
        for (i, r) in reqs.enumerated() {
            let y = CGFloat(i) * rowH
            let (name, color) = channel(r)
            g.fill(Path(roundedRect: CGRect(x: 0, y: y + rowH / 2 - 3, width: 6, height: 6), cornerRadius: 3), with: .color(color))
            g.draw(Text(Self.fit(name, 80, size: 9)).font(.mono(9, .semibold)).foregroundStyle(color), at: CGPoint(x: 12, y: y + rowH / 2), anchor: .leading)
            g.draw(Text(Date(timeIntervalSince1970: r.start).formatted(.dateTime.hour().minute().second())).font(.mono(8)).foregroundStyle(.white.opacity(0.45)),
                   at: CGPoint(x: left - 10, y: y + rowH / 2), anchor: .trailing)
            let endT = r.running ? now : r.lastAt
            // the whole turn, faint
            g.fill(Path(roundedRect: CGRect(x: x(r.start), y: y + 4, width: max(2, x(endT) - x(r.start)), height: rowH - 8), cornerRadius: 3),
                   with: .color(color.opacity(0.12)))
            // the MacBook's own steps around it: the phrase before, the spoken answer after
            if let m = mainSession, r.session == m,
               let tr = traces.first(where: { $0.start <= endT + 1 && $0.end >= r.start - 15 }) {
                for s in tr.steps where s.lane == .phrase || s.lane == .voice {
                    let e = s.end ?? now
                    g.fill(Path(roundedRect: CGRect(x: x(s.start), y: y + rowH / 2 - 3, width: max(2, x(e) - x(s.start)), height: 6), cornerRadius: 2),
                           with: .color((s.lane == .phrase ? Theme.human : Theme.ok).opacity(0.85)))
                }
            }
            for s in r.steps {
                let e = s.end ?? now
                let c = s.failed ? Theme.bad : (s.kind == .model ? Theme.llm : Theme.toolCall)
                g.fill(Path(roundedRect: CGRect(x: x(s.start), y: y + (s.kind == .model ? 6 : rowH / 2 + 1), width: max(2, x(e) - x(s.start)),
                                                height: s.kind == .model ? rowH / 2 - 7 : rowH / 2 - 7), cornerRadius: 2), with: .color(c.opacity(0.9)))
            }
            let models = r.steps.filter { $0.kind == .model }.count
            let tools = r.steps.filter { $0.kind == .tool }.map(\.name)
            let (out, oc) = outcome(r, now: now)
            let room = right - 12
            let detail = "модель ×\(models)\(tools.isEmpty ? "" : " · " + Set(tools).sorted().prefix(2).joined(separator: ", "))"
            if rowH >= 22 {
                g.draw(Text(Self.fit(out, room, size: 9)).font(.mono(9, .semibold)).foregroundStyle(oc), at: CGPoint(x: size.width - right + 10, y: y + rowH / 2 - 5), anchor: .leading)
                g.draw(Text(Self.fit(detail, room, size: 7.5)).font(.mono(7.5)).foregroundStyle(.white.opacity(0.45)),
                       at: CGPoint(x: size.width - right + 10, y: y + rowH / 2 + 6), anchor: .leading)
            } else {
                // A short row: the outcome only; what the turn used — in the turn's own bars.
                g.draw(Text(Self.fit(out, room, size: 8.5)).font(.mono(8.5, .semibold)).foregroundStyle(oc), at: CGPoint(x: size.width - right + 10, y: y + rowH / 2), anchor: .leading)
            }
        }
    }
}
