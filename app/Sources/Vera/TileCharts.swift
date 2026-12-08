import SwiftUI
import HermesBridge

/// Small pictures inside the scheme's tiles. All from real counts and timestamps; empty where nothing happened.

/// Flows over the last 10 minutes in 20-second bars: one series up from the middle, an optional second down.
struct FlowBars: View {
    let up: [Int]
    var down: [Int]? = nil
    let upColor: Color
    var downColor: Color = .white
    var upLabel = ""
    var downLabel = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Canvas { g, size in
                let n = up.count
                guard n > 0 else { return }
                let m = CGFloat(max(1, (up + (down ?? [])).max() ?? 1))
                let mid = down == nil ? size.height - 1 : size.height / 2
                let half = down == nil ? size.height - 2 : size.height / 2 - 1
                let bw = size.width / CGFloat(n)
                g.fill(Path(CGRect(x: 0, y: mid, width: size.width, height: 0.5)), with: .color(.white.opacity(0.15)))
                for i in 0..<n {
                    if up[i] > 0 {
                        let h = max(2, CGFloat(up[i]) / m * half)
                        g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * bw + 1, y: mid - h, width: bw - 2, height: h), cornerRadius: 1.5),
                               with: .color(upColor.opacity(0.85)))
                    }
                    if let down, down[i] > 0 {
                        let h = max(2, CGFloat(down[i]) / m * half)
                        g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * bw + 1, y: mid + 1, width: bw - 2, height: h), cornerRadius: 1.5),
                               with: .color(downColor.opacity(0.5)))
                    }
                }
            }
            HStack(spacing: 8) {
                Text("10 мин").font(.mono(7.5)).foregroundStyle(.white.opacity(0.35))
                if !upLabel.isEmpty { legend(upColor, upLabel, up.reduce(0, +)) }
                if let down, !downLabel.isEmpty { legend(downColor.opacity(0.6), downLabel, down.reduce(0, +)) }
                Spacer()
                Text("сейчас").font(.mono(7.5)).foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    private func legend(_ c: Color, _ text: String, _ n: Int) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1).fill(c).frame(width: 6, height: 6)
            Text("\(text) \(n)").font(.mono(7.5)).foregroundStyle(.white.opacity(0.55))
        }
    }
}

/// Today's model calls in a strip: each a dot, higher = slower answer; errors as red ticks.
struct CallDots: View {
    let calls: [LifeHistory.ModelCall]

    var body: some View {
        Canvas { g, size in
            guard let first = calls.first?.ts else {
                g.draw(Text("сегодня вызовов не было").font(.mono(8)).foregroundStyle(.white.opacity(0.35)), at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let to = max(Date().timeIntervalSince1970, first + 60)
            let maxMs = max(1000, calls.map(\.ms).max() ?? 1)
            g.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 0.5)), with: .color(.white.opacity(0.15)))
            for c in calls {
                let x = CGFloat((c.ts - first) / (to - first)) * (size.width - 6) + 3
                if c.failed {
                    g.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Theme.bad.opacity(0.8)))
                } else {
                    let y = size.height - 3 - CGFloat(c.ms / maxMs) * (size.height - 6)
                    g.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(Theme.human))
                }
            }
        }
    }
}

/// Day × hour: how much happened (model calls, tools, turns), brighter = more.
struct ActivityHeat: View {
    let grid: LifeHistory.Grid
    private static let wd: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "EE d"; return f }()
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { g, size in
                guard !grid.counts.isEmpty else { return }
                let left: CGFloat = 46, right: CGFloat = 40, bottom: CGFloat = 16
                let cw = (size.width - left - right) / 24, ch = (size.height - bottom) / CGFloat(grid.counts.count)
                let m = Double(max(1, grid.max))
                for (d, row) in grid.counts.enumerated() {
                    g.draw(Text(Self.wd.string(from: grid.days[d])).font(.mono(9)).foregroundStyle(.white.opacity(0.5)),
                           at: CGPoint(x: left - 6, y: CGFloat(d) * ch + ch / 2), anchor: .trailing)
                    for (h, v) in row.enumerated() {
                        let rect = CGRect(x: left + CGFloat(h) * cw + 1.5, y: CGFloat(d) * ch + 1.5, width: cw - 3, height: ch - 3)
                        g.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(Theme.subagent.opacity(v == 0 ? 0.05 : 0.18 + 0.8 * Double(v) / m)))
                    }
                    let total = row.reduce(0, +)
                    g.draw(Text(total > 0 ? "\(total)" : "").font(.mono(8.5)).foregroundStyle(Theme.subagent.opacity(0.8)),
                           at: CGPoint(x: size.width - right + 6, y: CGFloat(d) * ch + ch / 2), anchor: .leading)
                }
                for h in [0, 6, 12, 18, 23] {
                    g.draw(Text("\(h)").font(.mono(8)).foregroundStyle(.white.opacity(0.4)),
                           at: CGPoint(x: left + (CGFloat(h) + 0.5) * cw, y: size.height - 6))
                }
            }
            Text(grid.max == 0 ? "журнал пульса за неделю пуст" : "вызовы модели, инструменты и ходы по часам · справа — за день")
                .font(.mono(8.5)).foregroundStyle(.white.opacity(0.45))
        }
    }
}


/// «Сутки Веры»: a clock face, two rounds of 12 hours — the outer ring is 12–23 (the day), the inner one 0–11 (the night
/// and the morning), 12 on top, clockwise, as a wall clock. Only the automations: the dots on a ring are Hermes' cron
/// jobs in that hour — hollow — when each fires next (within a day), filled — what fired today (red — failed); an hour
/// with a job is lit. Activity has its own charts elsewhere. The hand is now, as long as its ring. Hovering an
/// hour shows it in words. Beside it — what comes next. Vera's own day (`VeraDay`): the night 23–05 is a violet line
/// inside the rings (no summary is offered then), the stroke at 04:00 is where her day turns, the pink one at 18:00 — the evening offer of the summary.
struct DayClock: View {
    let jobs: [HermesInventory.CronJob]
    @State private var hover: (hour: Int, at: CGPoint)?

    static let side: CGFloat = 92

    var body: some View {
        TimelineView(.every(60)) { ctx in
            let now = ctx.date
            HStack(alignment: .top, spacing: 8) {
                dial(now).frame(width: Self.side, height: Self.side)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hover = Self.hour(at: p).map { ($0, p) }
                        case .ended: hover = nil
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let h = hover {
                            Text(tip(h.hour, now))
                                .font(.mono(8)).foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 6).padding(.vertical, 4)
                                .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.hermes.opacity(0.5), lineWidth: 0.8))
                                .fixedSize()
                                .offset(x: h.at.x + 10, y: h.at.y + 10)
                                .allowsHitTesting(false)
                        }
                    }
                    .zIndex(1)
                list(upcoming(now), now)
            }
        }
    }

    private static let row: CGFloat = 11, gap: CGFloat = 2

    /// Every job: in one column, in two where one is too tall, and only when neither fits — scrolled.
    private func list(_ all: [HermesInventory.CronJob], _ now: Date) -> some View {
        GeometryReader { geo in
            let rows = Int((geo.size.height + Self.gap) / (Self.row + Self.gap))
            let half = (all.count + 1) / 2
            if all.count <= rows {
                column(all, now)
            } else if half <= rows, geo.size.width >= 340 {
                HStack(alignment: .top, spacing: 10) {
                    column(Array(all.prefix(half)), now).frame(maxWidth: .infinity, alignment: .leading)
                    column(Array(all.dropFirst(half)), now).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScrollView(.vertical) { column(all, now).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }

    private func column(_ part: [HermesInventory.CronJob], _ now: Date) -> some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(part, id: \.name) { j in
                HStack(spacing: 4) {
                    Text(j.nextRun.map { Self.time($0, now: now) } ?? "—").font(.mono(7.5, .semibold))
                        .foregroundStyle(Theme.hermes).frame(width: 30, alignment: .leading)
                    Text(j.name).font(.mono(7.5)).foregroundStyle(.white.opacity(j.failed ? 0.9 : 0.7)).lineLimit(1)
                    if j.failed { Text("✕").font(.mono(7.5, .bold)).foregroundStyle(Theme.warn) }
                }
                .frame(height: Self.row)
                .help([j.name, j.schedule, j.deliver.map { "доставка: \($0)" }, j.lastRun.map { "прошлый: \(Self.time($0, now: now)) · \(j.lastStatus ?? "?")" }]
                    .compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    /// Enabled jobs by their next run; paused ones last.
    private func upcoming(_ now: Date) -> [HermesInventory.CronJob] {
        jobs.sorted { a, b in
            switch (a.enabled ? a.nextRun : nil, b.enabled ? b.nextRun : nil) {
            case let (x?, y?): x < y
            case (_?, nil): true
            default: false
            }
        }
    }

    private static func time(_ d: Date, now: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) || d.timeIntervalSince(now) < 86400 && d > now ? "HH:mm" : "d.MM"
        return f.string(from: d)
    }

    // MARK: The face

    /// The rings' radii in a dial of `side`: the outer (12–23) and the inner (0–11), each 6 pt wide.
    private static var radius: CGFloat { side / 2 - 4 }
    private static func ring(_ hour: Int) -> CGFloat { hour >= 12 ? radius - 6 : radius - 15 }

    /// The angle of an hour on a 12-hour face: 12 (and 0) on top, clockwise.
    private static func angle(hour: Double) -> Double { hour.truncatingRemainder(dividingBy: 12) / 12 * 2 * .pi - .pi / 2 }

    private static func hours(_ d: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
    }

    /// The hour under a point of the dial: the sector by the angle, the ring by the distance (outer — 12–23, inner — 0–11).
    private static func hour(at p: CGPoint) -> Int? {
        let dx = p.x - side / 2, dy = p.y - side / 2, d = (dx * dx + dy * dy).squareRoot()
        guard d <= radius + 2, d >= radius - 20 else { return nil }
        var a = atan2(Double(dy), Double(dx)) + .pi / 2
        if a < 0 { a += 2 * .pi }
        let h = Int(a / (2 * .pi) * 12) % 12
        return d >= radius - 10.5 ? h + 12 : h
    }

    /// The cron jobs that fired today or fire within a day, by the hour (0–23) they are in.
    private func busyHours(_ now: Date) -> Set<Int> {
        let cal = Calendar.current
        var out = Set<Int>()
        for j in jobs {
            if let l = j.lastRun, cal.isDate(l, inSameDayAs: now) { out.insert(cal.component(.hour, from: l)) }
            if j.enabled, let n = j.nextRun, n > now, n.timeIntervalSince(now) < 86400 { out.insert(cal.component(.hour, from: n)) }
        }
        return out
    }

    /// The hour in words: its span and the cron jobs that fired in it today and fire in it next.
    private func tip(_ h: Int, _ now: Date) -> String {
        let cal = Calendar.current
        func inHour(_ d: Date) -> Bool { cal.component(.hour, from: d) == h }
        let fired = jobs.compactMap { j in j.lastRun.flatMap { cal.isDate($0, inSameDayAs: now) && inHour($0) ? "\(Self.time($0, now: now)) \(j.name)\(j.failed ? " ✕" : " ✓")" : nil } }
        let next = jobs.compactMap { j in j.enabled ? j.nextRun.flatMap { $0 > now && $0.timeIntervalSince(now) < 86400 && inHour($0) ? "\(Self.time($0, now: now)) \(j.name)" : nil } : nil }
        var lines = [String(format: "%02d:00–%02d:00", h, (h + 1) % 24) + (fired.isEmpty && next.isEmpty ? " · кронов нет" : "")]
        if h == VeraDay.startHour { lines.append("04:00 — у Веры начинаются новые сутки") }
        if h == VeraDay.eveningFrom { lines.append("18:00 — вечер: Вера ещё раз предложит сводку") }
        if h >= VeraDay.nightFrom || h < VeraDay.nightTo { lines.append("ночь — сводку не предлагаю") }
        lines += fired.map { "было: \($0)" } + next.map { "будет: \($0)" }
        return lines.joined(separator: "\n")
    }

    private func dial(_ now: Date) -> some View {
        let busy = busyHours(now), hovered = hover?.hour
        return Canvas { g, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func at(_ a: Double, _ rr: CGFloat) -> CGPoint { CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a)) }
            // The hours, each on its ring; an hour with a cron job is lit.
            for h in 0..<24 {
                let a0 = Self.angle(hour: Double(h)), a1 = a0 + 2 * .pi / 12
                var p = Path()
                p.addArc(center: c, radius: Self.ring(h), startAngle: .radians(a0 + 0.03), endAngle: .radians(a1 - 0.03), clockwise: false)
                let base = busy.contains(h) ? 0.32 : 0.08
                g.stroke(p, with: .color(Theme.hermes.opacity(h == hovered ? base + 0.3 : base)), lineWidth: 6)
            }
            // Vera's night (23–05): a violet line inside its hours; 04:00 — a stroke across the inner ring, the day turns.
            for h in Array(VeraDay.nightFrom..<24) + Array(0..<VeraDay.nightTo) {
                let a0 = Self.angle(hour: Double(h)), a1 = a0 + 2 * .pi / 12
                var p = Path()
                p.addArc(center: c, radius: Self.ring(h) - 4.5, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                g.stroke(p, with: .color(Theme.session.opacity(0.8)), lineWidth: 1.4)
            }
            let turn = Self.angle(hour: Double(VeraDay.startHour))
            var tick = Path(); tick.move(to: at(turn, Self.ring(VeraDay.startHour) - 5)); tick.addLine(to: at(turn, Self.ring(VeraDay.startHour) + 4))
            g.stroke(tick, with: .color(.white.opacity(0.85)), lineWidth: 1.2)
            // 18:00 — the evening offer of the summary: a pink stroke across the outer ring.
            let eve = Self.angle(hour: Double(VeraDay.eveningFrom))
            var evening = Path(); evening.move(to: at(eve, Self.ring(VeraDay.eveningFrom) - 5)); evening.addLine(to: at(eve, Self.ring(VeraDay.eveningFrom) + 4))
            g.stroke(evening, with: .color(Theme.vera), lineWidth: 1.6)
            // 12, 3, 6, 9 inside the inner ring.
            for h in stride(from: 0, to: 12, by: 3) {
                let a = Self.angle(hour: Double(h))
                g.draw(Text(h == 0 ? "12" : "\(h)").font(.mono(6.5)).foregroundStyle(.white.opacity(0.4)), at: at(a, Self.radius - 25))
            }
            // Cron: what fired today (filled), what fires within a day (hollow), on the ring of its hour.
            func dot(_ d: Date) -> CGPoint {
                let hh = Self.hours(d)
                return at(Self.angle(hour: hh), Self.ring(Int(hh)))
            }
            for j in jobs {
                if let last = j.lastRun, Calendar.current.isDate(last, inSameDayAs: now) {
                    let p = dot(last)
                    g.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)),
                           with: .color(j.failed ? Theme.warn : Theme.hermes))
                }
                if j.enabled, let next = j.nextRun, next > now, next.timeIntervalSince(now) < 86400 {
                    let p = dot(next)
                    g.stroke(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(Theme.hermes), lineWidth: 1.1)
                }
            }
            // Now: the hand reaches the ring of the current hour.
            let hh = Self.hours(now)
            var hand = Path(); hand.move(to: c); hand.addLine(to: at(Self.angle(hour: hh), Self.ring(Int(hh)) + 3))
            g.stroke(hand, with: .color(.white.opacity(0.75)), lineWidth: 1)
            g.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white.opacity(0.75)))
        }
    }
}
