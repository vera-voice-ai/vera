import SwiftUI
import HermesBridge
import VeraEars

/// What a click on the board selects; the detail panel shows it.
enum BoardPart: String, CaseIterable, Identifiable {
    case windows, voice, adapter, pulse
    case hermes, gateway, brain, hands, skills, memory
    case plugins, platforms, cron, mcp
    case provider, phoneCommands, macCommands
    var id: String { rawValue }

    var title: String {
        switch self {
        case .windows: "Разговор"
        case .voice: "Сенсоры"
        case .adapter: "Адаптер"
        case .pulse: "Пульс"
        case .hermes: "Hermes · версия и замок"
        case .gateway: "Шлюз Hermes"
        case .brain: "Мозг · модель"
        case .hands: "Руки · инструменты"
        case .skills: "Навыки"
        case .memory: "Память · данные"
        case .plugins: "Плагины Hermes"
        case .platforms: "Платформы"
        case .cron: "Расписание (cron)"
        case .mcp: "MCP-серверы"
        case .provider: "Провайдер модели"
        case .phoneCommands: "Команды iPhone"
        case .macCommands: "Команды MacBook"
        }
    }
}

/// The board as the scheme «Hermes — цельная плитка, вокруг наше»: fixed places, real flows as running dots.
struct OrganismBoard: View {
    let model: BoardModel
    var voice: VoiceModel?
    var phone: PhoneModel? = nil
    @State private var providerSetup = false
    @Environment(\.overlayLayer) private var layer

    static var size: CGSize { CGSize(width: outsidePlace.maxX + 30, height: max(pulseR.maxY, conversationsR.maxY) + 30) }

    // Places (docs/core-on-server.md): the board shows where each part runs. On top this MacBook — what it hears,
    // says and reads; under it, on the way down to the core, the Mac's link to it; in the middle the iPhone, the core's
    // server (Vera-core) and the services outside (the model's provider, Telegram); across the bottom the history —
    // «Разговоры» (Hermes' sessions, as text) on the left, «Пульс» (the same work in time) on the right.
    // The machines have depth (`DeviceBodies`): the MacBook's keyboard under its screen, the server's case behind Vera-core.
    static let macPlace = CGRect(x: 20, y: 30, width: 1680, height: EarsTile<EmptyView, EmptyView, EmptyView>.height + 40 + MacDeck.height + 10)
    /// «MacBook» — one block: the voice answer on top, the request side (chat input, microphone,
    /// analyzers) under a divider. What the laptop says first, then what it reads and hears.
    static let voiceR = CGRect(x: 50, y: macPlace.minY + 40, width: EarsTile<EmptyView, EmptyView, EmptyView>.width,
                               height: EarsTile<EmptyView, EmptyView, EmptyView>.height)
    /// The MacBook's keyboard, from the screen's lower edge toward the viewer.
    static let deckR = CGRect(x: voiceR.midX - MacDeck.width(screen: voiceR.width) / 2, y: voiceR.maxY,
                              width: MacDeck.width(screen: voiceR.width), height: MacDeck.height)
    /// The Mac's link to the core is a road, not a part: one straight line from «MacBook» down to Vera-core,
    /// with its live state on it (`LinkChip`), like the iPhone's line. `macLineX` — where it runs.
    /// Two straight vertical lines from under the MacBook to Vera-core's top edge, side by side: the link on the left,
    /// the music conveyor on its right, each with its live state on it.
    static var macLineX: CGFloat { voiceR.midX - 130 }
    static let middleY = macPlace.maxY + 64
    /// The music conveyor's line: from the core's buffer straight up into the MacBook («Память Мака» keeps it),
    /// right of the link.
    static var musicX: CGFloat { voiceR.midX + 130 }
    /// «iPhone» — the phone itself, drawn as a phone; its registry (Hermes' tools that reach it, its quick commands)
    /// behind «▸» inside.
    /// Its middle level with Vera-core's: the line runs from edge centre to edge centre.
    static let phoneR = CGRect(x: 40, y: hermes.midY - PhoneDeviceTile.size.height / 2, width: PhoneDeviceTile.size.width, height: PhoneDeviceTile.size.height)
    /// The server: its lid, then Vera-core as its front panel.
    static let serverPlace = CGRect(x: hermes.minX, y: middleY, width: hermes.width, height: ServerLid.height + hermes.height)
    /// Vera-core: its parts in three columns; centred under the MacBook and over «Пульс», so their lines run straight.
    static let hermes = CGRect(x: voiceR.midX - 420, y: middleY + ServerLid.height, width: 840, height: 740)
    /// Outside, to the right of the core: the model's provider and the Telegram bot (Hermes' platform).
    static let outsidePlace = CGRect(x: 1310, y: hermes.minY - 40, width: 390, height: 400)
    /// Telegram on top, near Hermes' «Платформы»; the provider under it, facing the brain's calls.
    static let telegramR = CGRect(x: 1330, y: hermes.minY + 10, width: 350, height: 120)
    static let provider = CGRect(x: 1330, y: hermes.minY + 160, width: 350, height: 170)
    static let bottomY = serverPlace.maxY + 60
    /// «Пульс» — the whole history across the bottom: «Разговоры» on its left (Hermes' sessions, the work as text),
    /// the requests, the turn and the week on its right (the same work in time).
    static let pulseR = CGRect(x: 20, y: bottomY, width: 1680, height: max(560, ConversationsTile.height + 64))
    /// «Разговоры» inside «Пульс»: the channels (MacBook, iPhone, Telegram), each one Hermes session.
    static let conversationsR = CGRect(x: 36, y: bottomY + 46, width: 440, height: ConversationsTile.height)
    /// Where the pulse's own content starts, right of «Разговоры».
    static let pulseContentX: CGFloat = conversationsR.maxX + 30 - pulseR.minX

    private static func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    /// The scheme's lines: real roads of data between places, one line for a road both ways (dots run in each
    /// direction on the same line), and the short mechanics inside «Сенсоры». «Разговоры» have no lines: they are the
    /// sessions' history, not a road. Channels without a path here are counted but not drawn.
    static var paths: [FlowChannel: [CGPoint]] {
        let h = hermes, pr = provider, tg = telegramR, ph = phoneR
        // MacBook ↔ Vera-core: one road, straight down — the phrase and the typed line go down, the answer comes back
        // up to the voice; the gateway's calls and events run along the same line.
        // From the laptop's front edge into the back of the server's case.
        let macDown = [p(macLineX, deckR.maxY), p(macLineX, serverPlace.minY)], macUp = Array(macDown.reversed())
        // Straight lines where the places face each other: the iPhone ↔ Vera-core (the phone talks to the core itself,
        // no Mac in between), Vera-core ↔ Telegram (its platform) and ↔ the model's provider (its brain's calls).
        let phoneLine = [p(ph.maxX, ph.midY), p(h.minX, h.midY)]
        let toTelegram = [p(h.maxX, tg.midY), p(tg.minX, tg.midY)]
        let toProvider = [p(h.maxX, pr.midY), p(pr.minX, pr.midY)]
        // The music conveyor: the core's buffer straight up into the MacBook, beside the link.
        let musicLine = [p(musicX, serverPlace.minY), p(musicX, deckR.maxY)]
        return [
            .windowsToAdapter: macDown, .voiceToAdapter: macDown,
            .adapterToVoice: macUp, .adapterToChannel: macUp,
            .adapterToHermes: macDown, .hermesToAdapter: macUp,
            .phoneToCore: phoneLine, .coreToPhone: Array(phoneLine.reversed()),
            .telegram: Array(toTelegram.reversed()),
            .hermesToProvider: toProvider, .providerToHermes: Array(toProvider.reversed()),
            // The brain calls its hands: from «Мозг» (second column) to «Руки» (third), across the gap between them.
            .hands: [p(h.minX + 544, h.minY + 120), p(h.minX + 570, h.minY + 120)],
            // The journal vera-pulse writes inside Vera-core, down to «Пульс»: its lines travel as the gateway's events
            // (live) and its backlog method (on connect), through the link — the label says so.
            .adapterToPulse: [p(h.midX, h.maxY), p(h.midX, pulseR.minY)],
            .musicPull: musicLine,
        ]
    }
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ServerLid(title: coreTitle, note: coreNote).frame(width: Self.hermes.width, height: ServerLid.height + ServerLid.behind)
                .offset(x: Self.serverPlace.minX, y: Self.serverPlace.minY)

            // The laptop's keyboard under «MacBook»: the tile is its screen.
            MacDeck().frame(width: Self.deckR.width, height: Self.deckR.height).offset(x: Self.deckR.minX, y: Self.deckR.minY)
            // «MacBook»: the voice answer on top, the chat, the microphone and its analyzers below —
            // what the laptop says, reads and hears.
            place(Self.voiceR, .voice) {
                if let voice {
                    EarsTile(voice: voice, footer: voiceFooter,
                             versions: [model.boxVersions["sherpa-onnx"].map { "sherpa-onnx \($0)" }, model.boxVersions["модели ушей"]]
                                .compactMap { $0 }.joined(separator: " · "),
                             mouthVersions: [model.boxVersions["голос"], "Swift · onnxruntime"]
                                .compactMap { $0 }.joined(separator: " · "),
                             chat: { ChatInputCard(chat: voice.chat, voice: voice).overlaySource(.chat) },
                             buttons: { voiceButtons(voice) },
                             memory: { MacStorageTile(storage: model.macStorage, coreOnServer: model.coreSite == .server, dataRoot: model.runtime.dataRoot) })
                }
            }
            place(Self.telegramR, .platforms) { TelegramTile(model: model).overlaySource(.telegram) }
            if let phone {
                place(Self.phoneR, .windows) { PhoneDeviceTile(phone: phone) }
            }
            place(Self.pulseR, .pulse) { pulseTile }
            place(Self.conversationsR, .windows) { ConversationsTile(model: model, voice: voice, phone: phone) }
            HermesTile(model: model, main: main).slot("Vera-core", Self.hermes.size).offset(x: Self.hermes.minX, y: Self.hermes.minY)
            place(Self.provider, .provider) { providerTile.overlaySource(.provider) }
            FlowLayer(model: model)
            lineLabels
            // The Mac's road to the core, live, on its line (half-way between the MacBook's band and the core's place).
            LinkChip(model: model, voice: voice, waiting: main?.transcript.pending.count ?? 0)
                .fixedSize()
                .position(x: Self.macLineX, y: (Self.deckR.maxY + Self.serverPlace.minY) / 2)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }

    // MARK: Tiles

    private func place<V: View>(_ r: CGRect, _ part: BoardPart, @ViewBuilder _ content: () -> V) -> some View {
        content()
            .slot("\(part.title) · \(String(describing: V.self).prefix { $0 != "<" })", r.size)
            .offset(x: r.minX, y: r.minY)
    }

    private var main: ChatModel? { voice?.chat }

    private func ago(_ d: Date) -> String { Format.ago(d.timeIntervalSince1970, now: Date()) }

    private var voiceFooter: String {
        guard let v = voice else { return "" }
        var parts = ["фраз \(v.phrases)"]
        if let t = v.lastTiming { parts.append("последняя \(String(format: "%.1f", t.seconds)) с, дочитала за \(t.decodeMs) мс") }
        if v.interruptions > 0 { parts.append("перебили \(v.interruptions)") }
        if v.backgroundCount > 0 { parts.append("записано \(v.backgroundCount)") }
        if v.wakes > 0 { parts.append("«Привет, Вера» \(v.wakes)") }
        return parts.joined(separator: " · ")
    }

    static func db(_ v: Double) -> String { String(format: "%.0f", v).replacingOccurrences(of: "-", with: "−") }

    /// ⌘L — talk now / stop (no button on the board: the microphone card has Vera's own switch).
    private func voiceButtons(_ v: VoiceModel) -> some View {
        Button { Task { await v.toggle() } } label: { EmptyView() }
            .buttonStyle(.plain).keyboardShortcut("l", modifiers: .command)
            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    /// «Пульс» — our observation in one tile: the summary from the vera-pulse journal, the turn laid out in time
    /// («Ход») with the last turns, and the journal's raw lanes. It only watches.
    private var pulseTile: some View {
        let st = model.pulse.statsToday()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Theme.vera).frame(width: 9, height: 9)
                Text("Пульс").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                Text("сегодня: сессий \(st.sessions.count) · модель \(st.llmCalls) · ошибок \(st.llmErrors) · инструментов \(st.tools.values.reduce(0) { $0 + $1.calls }) · токены \(Format.count(st.tokensIn))→\(Format.count(st.tokensOut)) · последнее: \(model.pulse.events.last.map { "\($0.kind) \(Format.ago($0.ts, now: Date()))" } ?? "журнал пуст")")
                    .font(.mono(8.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Spacer()
            }
            // «Разговоры» sit on the left (drawn over this space); the requests, the turn and the week on the right.
            VStack(alignment: .leading, spacing: 8) {
                RequestsStrip(model: model, mainSession: main?.sessionId, phoneSession: phone?.chat.sessionId).frame(height: 200)
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
                TurnStrip(model: model, mainSession: main?.sessionId, phoneSession: phone?.chat.sessionId, framed: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    Text("НЕДЕЛЯ · по часам").font(.mono(9, .bold)).tracking(1.2).foregroundStyle(Theme.vera)
                    ActivityHeat(grid: model.activity)
                }
            }
            .padding(.leading, Self.pulseContentX - 14)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .partFrame(Theme.vera, dashed: false)
    }

    private var providerTile: some View {
        let s = model.pulse.stats
        let current = main?.transcript.model ?? s.models.max { $0.value < $1.value }?.key
        return Plate(title: "Провайдер", color: Theme.config, origin: nil, lines: [
            current ?? "модель ещё не вызывалась",
            model.modelToday,
        ] + planLine, footer: "", state: s.llmErrors > 0 && s.llmCalls == s.llmErrors ? Theme.bad : nil,
                     visual: AnyView(CallDots(calls: model.modelCalls)), visualHeight: 26,
                     settings: ("настроить", { if let layer { layer.toggle(.provider) } else { providerSetup.toggle() } }))
            .sheet(isPresented: $providerSetup) { ProviderSetup(board: model, done: { providerSetup = false }).frame(width: 1000, height: 680).background(Theme.background) }
    }

    /// The plan's limits as Hermes reads them: «лимиты 5 ч 23% · неделя 8% · месяц 3%».
    private var planLine: [String] {
        guard let u = model.accountUsage else { return [] }
        if u.windows.isEmpty { return ["лимитов у \(u.provider) Hermes не знает"] }
        return ["лимиты " + u.windows.map { w in
            "\(AccountUsage.shortLabel(w.label)) \(w.usedPercent.map { "\(Int($0.rounded()))%" } ?? "—")"
        }.joined(separator: " · ")]
    }

    // MARK: Line labels

    /// Where the core runs: the owner's server (its short host name from `core_server`) or this Mac.
    private var coreTitle: String {
        guard model.coreSite == .server, let server = LocalSettings.load(dataRoot: model.runtime.dataRoot).coreServer else {
            return "ЭТОТ МАК · ЯДРО"
        }
        let host = server.split(separator: "@").last.map(String.init) ?? server
        return (host.split(separator: ".").first.map(String.init) ?? host).uppercased() + " · СЕРВЕР ЯДРА"
    }
    private var coreNote: String { model.coreSite == .server ? "Hermes под пользователем vera, всегда включён" : "Hermes внутри приложения" }

    private var lineLabels: some View {
        ZStack(alignment: .topLeading) {
            label("журнал vera-pulse · событиями шлюза, по связи", at: CGPoint(x: Self.hermes.midX, y: (Self.hermes.maxY + Self.pulseR.minY) / 2))
            label("WS · Access", at: CGPoint(x: (Self.phoneR.maxX + Self.hermes.minX) / 2, y: Self.hermes.midY - 14))
            label("бот", at: CGPoint(x: (Self.hermes.maxX + Self.provider.minX) / 2, y: Self.telegramR.midY - 14))
            label("модель", at: CGPoint(x: (Self.hermes.maxX + Self.provider.minX) / 2, y: Self.provider.midY - 14))
            if model.coreSite == .server {
                // On its line, as the link's chip on its own.
                let c = FlowLayer.color(.musicPull)
                HStack(spacing: 6) {
                    Image(systemName: "music.note").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(c)
                    Text(musicLabel).font(.mono(8.5, .semibold)).foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Theme.background, in: Capsule())
                .overlay(Capsule().stroke(c.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: Theme.ourDash)))
                .fixedSize()
                .position(x: Self.musicX, y: (Self.deckR.maxY + Self.serverPlace.minY) / 2)
            }
        }
    }

    /// The conveyor's line: what waits in the core's buffer, as the Mac saw it on its last take.
    private var musicLabel: String {
        guard let p = model.macStorage.reading.pull else { return "музыка · ещё не забирала" }
        return p.ok ? "музыка · \(p.bufferFiles) в буфере" : "музыка · не забрала"
    }

    private func label(_ text: String, at p: CGPoint) -> some View {
        Text(text).font(.mono(8)).foregroundStyle(.white.opacity(0.5))
            .padding(.horizontal, 3).background(Theme.background)
            .fixedSize()
            .position(p)
    }
}

/// Lines of every channel and the dots of the traffic Vera actually saw on them.
struct FlowLayer: View {
    let model: BoardModel
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.flows.active)) { ctx in
            Canvas { g, _ in
                var paths = OrganismBoard.paths
                // The conveyor exists only with the core on the server.
                if model.coreSite != .server { paths[.musicPull] = nil }
                for (channel, pts) in paths {
                    let color = Self.color(channel)
                    var path = Path()
                    path.addLines(pts)
                    g.stroke(path, with: .color(color.opacity(0.35)), style: StrokeStyle(lineWidth: 1.4, dash: [5, 5]))
                    if let last = pts.last, let prev = pts.dropLast().last {
                        g.fill(Self.arrow(from: prev, to: last), with: .color(color.opacity(0.6)))
                    }
                }
                for pulse in model.flows.pulses {
                    guard let pts = paths[pulse.channel] else { continue }
                    let t = ctx.date.timeIntervalSince(pulse.at) / FlowMonitor.flight
                    guard t >= 0, t <= 1 else { continue }
                    let p = Self.point(on: pts, at: t)
                    let color = Self.color(pulse.channel)
                    g.fill(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(color.opacity(0.25)))
                    g.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(color))
                }
            }
            .onChange(of: ctx.date) { _, _ in if model.flows.active { model.trimFlows() } }
        }
        .frame(width: OrganismBoard.size.width, height: OrganismBoard.size.height)
        .allowsHitTesting(false)
    }

    static func color(_ c: FlowChannel) -> Color {
        switch c {
        case .windowsToAdapter, .voiceToAdapter: Theme.vera
        case .channelToAdapter, .adapterToChannel, .earsMerge, .telegramToChannel, .phoneToCore, .coreToPhone: Theme.session
        case .adapterToVoice: Theme.ok
        case .micToGate, .micToEars, .turnJudge: Theme.human
        case .judgeToEars: Theme.human
        case .gateToEars: Theme.llm
        case .adapterToHermes, .hermesToAdapter: Theme.hermes
        case .adapterToPulse, .pluginToPulse: Theme.subagent
        case .telegram: Theme.hermes
        case .hermesToProvider, .providerToHermes: Theme.config
        case .hands: Theme.tool
        case .musicPull: Theme.session
        }
    }

    static func point(on pts: [CGPoint], at t: Double) -> CGPoint {
        let segs = zip(pts, pts.dropFirst()).map { ($0, $1, hypot($1.x - $0.x, $1.y - $0.y)) }
        let total = segs.reduce(0) { $0 + $1.2 }
        var left = total * t
        for (a, b, len) in segs {
            if left <= len, len > 0 {
                let k = left / len
                return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
            }
            left -= len
        }
        return pts.last ?? .zero
    }

    static func arrow(from a: CGPoint, to b: CGPoint) -> Path {
        let ang = atan2(b.y - a.y, b.x - a.x)
        let l: CGFloat = 9, w: CGFloat = 4.5
        let base = CGPoint(x: b.x - l * cos(ang), y: b.y - l * sin(ang))
        var p = Path()
        p.move(to: b)
        p.addLine(to: CGPoint(x: base.x - w * sin(ang), y: base.y + w * cos(ang)))
        p.addLine(to: CGPoint(x: base.x + w * sin(ang), y: base.y - w * cos(ang)))
        p.closeSubpath()
        return p
    }
}

/// The scheme's legend, in the window's top-right corner over the board (`BoardCorner`), folds away: what a border and each line colour mean. Line colours come from
/// `FlowLayer.color`, so the legend cannot drift from the drawing.
struct BoardLegend: View {
    private static let lines: [(FlowChannel, String)] = [
        (.windowsToAdapter, "MacBook ↔ ядро: фраза и чат туда, ответ — в голос"),
        (.adapterToHermes, "связь ↔ шлюз Hermes (SSH, когда ядро на сервере)"),
        (.phoneToCore, "iPhone ↔ ядро напрямую (WebSocket · Cloudflare Access)"),
        (.hands, "вызов инструмента (руки)"),
        (.telegram, "бот Telegram ↔ платформы Hermes"),
        (.hermesToProvider, "запрос к модели ↔ провайдер"),
        (.adapterToPulse, "журнал vera-pulse в ядре → «Пульс» (события шлюза)"),
        (.musicPull, "музыка: буфер ядра → «Память Мака» (music-pull, раз в 10 мин)"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ЛЕГЕНДА").font(.mono(9, .bold)).tracking(1.4).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4).stroke(Theme.vera.opacity(0.8), style: StrokeStyle(lineWidth: 1.4, dash: Theme.ourDash))
                    .frame(width: 30, height: 14)
                Text("наше — плитка пунктиром").font(.mono(8.5)).foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4).stroke(Theme.hermes.opacity(0.9), lineWidth: 1.4).frame(width: 30, height: 14)
                Text("подключённое — сплошной: Hermes, провайдер, Telegram").font(.mono(8.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            ForEach(Self.lines, id: \.0) { channel, text in
                HStack(spacing: 8) {
                    Canvas { g, size in
                        var p = Path(); p.move(to: CGPoint(x: 0, y: size.height / 2)); p.addLine(to: CGPoint(x: size.width - 6, y: size.height / 2))
                        let c = FlowLayer.color(channel)
                        g.stroke(p, with: .color(c.opacity(0.6)), style: StrokeStyle(lineWidth: 1.4, dash: [5, 5]))
                        g.fill(FlowLayer.arrow(from: CGPoint(x: 0, y: size.height / 2), to: CGPoint(x: size.width, y: size.height / 2)), with: .color(c.opacity(0.8)))
                    }
                    .frame(width: 30, height: 10)
                    Text(text).font(.mono(8.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Theme.vera.opacity(0.25)).frame(width: 14, height: 14)
                    Circle().fill(Theme.vera).frame(width: 8, height: 8)
                }.frame(width: 30)
                Text("точка — настоящий трафик, бежит по линии").font(.mono(8.5)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.contourFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12), lineWidth: 1))
    }
}
