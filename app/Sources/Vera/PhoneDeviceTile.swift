import HermesBridge
import PhoneWire
import SwiftUI

/// «iPhone» — the phone itself on the scheme (ours: the app Vera on the owner's iPhone, a sensor like «Сенсоры
/// MacBook»). It talks to the core on the server itself; what is shown here is what it told the core (plugin
/// vera-phone): whether it is on the line, what its conversation does, the last thing it said, its navigator, its
/// activity journal and its memory. The ears, the voice, the map and the music run on the phone.
struct PhoneDeviceTile: View {
    let phone: PhoneModel
    static let size = CGSize(width: 300, height: 540)

    var body: some View {
        TimelineView(.every(1)) { ctx in
            let s = phone.summary
            ZStack(alignment: .top) {
                // The phone: a solid body (a shell, as the MacBook and Vera-core), its screen inside, the island on top.
                RoundedRectangle(cornerRadius: 44).fill(Theme.contourFill)
                RoundedRectangle(cornerRadius: 44)
                    .stroke(Theme.vera.opacity(0.8), lineWidth: 1.6)
                RoundedRectangle(cornerRadius: 36).fill(Theme.background.opacity(0.85)).padding(8)
                island(s, ctx.date).padding(.top, 16)
                VStack(alignment: .leading, spacing: 9) {
                    statusBar(s, ctx.date)
                    HStack(spacing: 6) {
                        Text("iPhone").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                        Text("приложение Vera").font(.mono(8)).foregroundStyle(.white.opacity(0.45))
                        Spacer()
                    }
                    talkRing(s)
                    HStack(alignment: .top, spacing: 8) {
                        widget("СЕГОДНЯ", Theme.human) { today(s, ctx.date) }
                        widget(phone.trackMap.week ? "НЕДЕЛЯ" : "ПУТЬ", Theme.session) {
                            if phone.trackMap.week {
                                PhoneTrack(days: s.week, visits: s.weekVisits, map: phone.trackMap.shot, empty: "за неделю не двигался")
                            } else {
                                PhoneTrack(days: [s.track], visits: s.visits, map: phone.trackMap.shot)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            HStack(spacing: 3) {
                                Button { phone.trackMap.week.toggle() } label: {
                                    Text(phone.trackMap.week ? "день" : "7 дн").font(.mono(6.5, .semibold)).foregroundStyle(Theme.session)
                                        .padding(.horizontal, 4).padding(.vertical, 1.5).background(.black.opacity(0.55), in: Capsule())
                                }
                                .buttonStyle(.plain).help("Путь за сегодня или за последние 7 дней")
                                MapKeyButton(map: phone.trackMap)
                            }
                            .padding(6)
                        }
                    }
                    .frame(height: 118)
                    HStack(alignment: .top, spacing: 8) {
                        widget("КАРТА", Theme.tool) { navigator(s, ctx.date) }
                        widget("МУЗЫКА", Theme.session) { music(ctx.date) }
                    }
                    .frame(height: 84)
                    widget("ПАМЯТЬ", .white.opacity(0.6)) { memory(s) }
                        .frame(height: 50)
                    said
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Spacer(minLength: 4)
                        Text("команды").font(.mono(8, .semibold)).foregroundStyle(.white.opacity(0.55))
                        InfoButton(part: .phoneCommands, model: phone.board, color: Theme.vera)
                    }
                    Capsule().fill(.white.opacity(0.35)).frame(width: 96, height: 4).frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 22).padding(.top, 50).padding(.bottom, 14)
            }
            .frame(width: Self.size.width, height: Self.size.height)
        }
    }

    // MARK: Screen parts

    /// The island: what the phone's conversation does now, as its Live Activity shows it.
    private func island(_ s: PhoneModel.Summary, _ now: Date) -> some View {
        // Offline the Mac does not know what the island shows: an empty island (the ring below says «не на связи» once).
        let (word, color) = s.online ? (s.talk.map { Self.stage($0.stage, paused: $0.paused) } ?? ("на связи", Theme.ok)) : ("", Color.clear)
        return HStack(spacing: 6) {
            if !word.isEmpty {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(word).font(.mono(7.5, .semibold)).foregroundStyle(color).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 92, minHeight: 24)
        .background(.black, in: Capsule())
    }

    /// Like the phone's own status bar: is it on the line with the core, its network and charge (from its journal).
    private func statusBar(_ s: PhoneModel.Summary, _ now: Date) -> some View {
        HStack(spacing: 6) {
            Circle().fill(s.online ? Theme.ok : .white.opacity(0.35)).frame(width: 6, height: 6)
            Text(s.online ? "с ядром" : s.seen.map { "был \(Format.ago($0.timeIntervalSince1970, now: now))" } ?? "")
                .font(.mono(8, .semibold)).foregroundStyle(s.online ? Theme.ok : .white.opacity(0.5)).lineLimit(1)
            Spacer(minLength: 4)
            if let n = s.network { Text(n).font(.mono(8)).foregroundStyle(.white.opacity(0.6)) }
            if let b = s.battery, b >= 0 {
                Text("\(Int(b * 100))%").font(.mono(8, .semibold)).foregroundStyle(.white.opacity(0.75))
                BatteryGlyph(level: b, charging: s.charging)
            }
        }
    }

    /// The conversation's stage as the phone's main screen draws it: a ring and a word.
    private func talkRing(_ s: PhoneModel.Summary) -> some View {
        let (word, color) = s.online ? (s.talk.map { Self.stage($0.stage, paused: $0.paused) } ?? ("разговор выключен", Color.white.opacity(0.5)))
                                     : ("телефон не на связи", Color.white.opacity(0.35))
        let names = ["automotive": "едешь", "cycling": "на велосипеде", "running": "бежишь", "walking": "идёшь", "stationary": "на месте"]
        return HStack(spacing: 12) {
            ZStack {
                Circle().stroke(color.opacity(0.25), lineWidth: 6)
                Circle().trim(from: 0, to: s.online ? 1 : 0.2).stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "waveform").font(.system(size: 18, weight: .semibold)).foregroundStyle(color)
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                Text(word).font(.system(size: 14, weight: .semibold)).foregroundStyle(color).lineLimit(2)
                if let a = s.activity, let n = names[a] {
                    Text(n).font(.mono(8.5)).foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func widget<C: View>(_ title: String, _ color: Color, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.mono(7, .bold)).tracking(0.8).foregroundStyle(color.opacity(0.9))
            content()
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
    }

    /// Steps and distance today, the steps by hour (the pedometer's lines) and what the activity journal has gathered.
    @ViewBuilder private func today(_ s: PhoneModel.Summary, _ now: Date) -> some View {
        Text(s.steps > 0 ? s.steps.formatted(.number.locale(Theme.locale)) : "—").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
        Text(s.metres > 0 ? String(format: "шагов · %.1f км", Double(s.metres) / 1000) : "шагов сегодня нет")
            .font(.mono(7.5)).foregroundStyle(.white.opacity(0.5))
        HourBars(values: s.hours, color: Theme.human).frame(height: 26)
        Text(journalLine(s, now)).font(.mono(6.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder private func navigator(_ s: PhoneModel.Summary, _ now: Date) -> some View {
        if let n = s.nav {
            Text(Self.phase(n.phase)).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(n.phase == "guiding" ? Theme.ok : n.phase == "failed" ? Theme.warn : .white.opacity(0.85)).lineLimit(1)
            if let d = n.destination { Text("«\(d)»").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.8)).lineLimit(1) }
            if let sec = n.remainingSeconds, sec > 0, ["ready", "guiding"].contains(n.phase) {
                Text("\(Int((sec / 60).rounded())) мин\(n.remainingMeters.map { String(format: " · %.1f км", $0 / 1000) } ?? "")")
                    .font(.mono(8)).foregroundStyle(.white.opacity(0.6))
            }
        } else {
            Text("ещё не присылал").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
        }
    }

    @ViewBuilder private func music(_ now: Date) -> some View {
        let m = phone.musicMirror
        Text(m.tracks > 0 ? "\(m.tracks)" : "—").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
        Text(m.tracks > 0 ? "треков на телефоне" : "на телефоне пусто").font(.mono(7.5)).foregroundStyle(.white.opacity(0.5))
        if let at = m.synced { Text("перенесено \(Format.ago(at.timeIntervalSince1970, now: now))").font(.mono(7.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1) }
    }

    /// The phone's memory as one bar: Vera's music, the rest of the app, free.
    @ViewBuilder private func memory(_ s: PhoneModel.Summary) -> some View {
        if let m = s.storage {
            let total = Double(max(1, m.app + m.free)), music = Double(m.music), other = Double(max(0, m.app - m.music))
            VStack(alignment: .leading, spacing: 3) {
                GeometryReader { g in
                    HStack(spacing: 1.5) {
                        Rectangle().fill(Theme.session).frame(width: g.size.width * music / total)
                        Rectangle().fill(Theme.vera.opacity(0.8)).frame(width: max(1.5, g.size.width * other / total))
                        Rectangle().fill(.white.opacity(0.12))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 7)
                Text("музыка \(DataUsage.bytes(m.music)) · Вера \(DataUsage.bytes(m.app - m.music)) · свободно \(DataUsage.bytes(m.free))")
                    .font(.mono(7.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
        } else {
            Text("телефон ещё не прислал").font(.mono(7.5)).foregroundStyle(.white.opacity(0.4))
        }
    }

    /// The last thing said or typed on the phone, in its session «iPhone».
    @ViewBuilder private var said: some View {
        if let l = phone.chat.transcript.items.last(where: { if case .user = $0.kind { true } else { false } }), case .user(let t) = l.kind {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("ты").font(.mono(8, .semibold)).foregroundStyle(Theme.human)
                Text(t).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
            }
        }
    }

    private func journalLine(_ s: PhoneModel.Summary, _ now: Date) -> String {
        guard let at = s.updated else { return s.loaded ? "журнала в ядре нет" : "ядро ещё не ответило" }
        return "журнал \(s.today.values.reduce(0, +)) стр · \(s.days) дн · \(Format.ago(at.timeIntervalSince1970, now: now))"
    }

    static func stage(_ s: String, paused: Bool) -> (String, Color) {
        if paused, s != "off", s != "speaking" { return ("ждёт «Привет, Вера»", Theme.vera.opacity(0.6)) }
        switch s {
        case "listening": return ("слушает", Theme.vera)
        case "hearing": return ("слышит речь", Theme.human)
        case "thinking": return ("ждёт Hermes", Theme.llm)
        case "speaking": return ("говорит", Theme.ok)
        case "starting": return ("включается", .white.opacity(0.6))
        default: return ("разговор выключен", .white.opacity(0.5))
        }
    }

    static func phase(_ p: String) -> String {
        switch p {
        case "idle": "без маршрута"
        case "routing": "строит маршрут"
        case "ready": "маршрут готов"
        case "guiding": "ведёт"
        case "arrived": "приехали"
        case "failed": "ошибка"
        case "unavailable": "нет ключа Google"
        default: p
        }
    }
}

/// The battery as iOS draws it: a body filled to the level, green while charging, amber when low.
struct BatteryGlyph: View {
    let level: Double
    var charging = false

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5).stroke(.white.opacity(0.6), lineWidth: 1).frame(width: 20, height: 10)
                RoundedRectangle(cornerRadius: 1.5).fill(charging ? Theme.ok : level < 0.2 ? Theme.warn : .white.opacity(0.85))
                    .frame(width: max(2, 16 * level), height: 6).padding(.leading, 2)
            }
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.6)).frame(width: 1.5, height: 4)
        }
    }
}

/// 24 bars, one per local hour; the current hour brighter.
struct HourBars: View {
    let values: [Int]
    var color: Color

    var body: some View {
        Canvas { g, size in
            guard values.count == 24 else { return }
            let m = Double(max(1, values.max() ?? 1)), w = size.width / 24
            let now = Calendar.current.component(.hour, from: Date())
            for (i, v) in values.enumerated() {
                let h = max(1, size.height * Double(v) / m)
                let r = CGRect(x: Double(i) * w + 0.5, y: size.height - h, width: max(1, w - 1.5), height: h)
                g.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(color.opacity(v == 0 ? 0.15 : i == now ? 1 : 0.6)))
            }
        }
    }
}

/// The day's path as a shape (no map): the points in time order, the places visited as dots, the last point bright.
struct PhoneTrack: View {
    /// Paths in time order, a day each (oldest first): older days dimmer; the newest point is «now».
    let days: [[(lat: Double, lon: Double)]]
    let visits: [(lat: Double, lon: Double)]
    /// Apple's map around the path (`TrackMap`); nil — the path's shape alone.
    var map: TrackMap.Shot? = nil
    var empty = "сегодня не двигался"

    var body: some View {
        Canvas { g, size in
            let all = days.flatMap { $0 } + visits
            guard all.count > 1 else {
                g.draw(Text(empty).font(.mono(7.5)).foregroundStyle(.white.opacity(0.4)), at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let pt: ((lat: Double, lon: Double)) -> CGPoint
            if let map {
                // The picture fills the widget (its shape is the widget's), cropped at the edges if need be.
                let s = max(size.width / TrackMap.size.width, size.height / TrackMap.size.height)
                let frame = CGRect(x: (size.width - TrackMap.size.width * s) / 2, y: (size.height - TrackMap.size.height * s) / 2,
                                   width: TrackMap.size.width * s, height: TrackMap.size.height * s)
                g.draw(Image(nsImage: map.image), in: frame)
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.15)))
                pt = { map.point($0.lat, $0.lon, in: frame) }
            } else {
                let lats = all.map(\.lat), lons = all.map(\.lon)
                let midLat = (lats.min()! + lats.max()!) / 2
                // Metres-ish: a degree of longitude shrinks with latitude.
                let k = cos(midLat * .pi / 180)
                let spanX = max(1e-5, (lons.max()! - lons.min()!) * k), spanY = max(1e-5, lats.max()! - lats.min()!)
                let scale = min((size.width - 8) / spanX, (size.height - 8) / spanY)
                let ox = (size.width - spanX * scale) / 2, oy = (size.height - spanY * scale) / 2
                let minLon = lons.min()!, maxLat = lats.max()!
                pt = { CGPoint(x: ox + ($0.lon - minLon) * k * scale, y: oy + (maxLat - $0.lat) * scale) }
            }
            for (n, track) in days.enumerated() {
                var path = Path()
                for (i, p) in track.enumerated() { i == 0 ? path.move(to: pt(p)) : path.addLine(to: pt(p)) }
                let fresh = days.count < 2 ? 1 : 0.35 + 0.65 * Double(n) / Double(days.count - 1)
                if map != nil { g.stroke(path, with: .color(.black.opacity(0.6 * fresh)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)) }
                g.stroke(path, with: .color(Theme.session.opacity((map == nil ? 0.85 : 1) * fresh)),
                         style: StrokeStyle(lineWidth: map == nil ? 1.5 : 2, lineCap: .round, lineJoin: .round))
            }
            for v in visits { let c = pt(v); g.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(Theme.human)) }
            if let last = days.last(where: { !$0.isEmpty })?.last { let c = pt(last); g.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(Theme.ok)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

