import SwiftUI
import HermesBridge
import VeraEars
import VeraMusic

/// The middle of the MacBook's top row: Vera's sphere (her voice, live), what she answered, and the three switches of
/// the Mac's voice under it — background recording (the microphone always open), Vera (every phrase goes to the agent,
/// or she waits for «Привет, Вера») and answers spoken aloud, with their speed.
struct VoiceCenter: View {
    @Bindable var voice: VoiceModel

    var body: some View {
        VStack(spacing: 4) {
            AnswerSphere(voice: voice).frame(width: 262, height: 272)
                .help("\(voice.voiceName)\(voice.interruptions > 0 ? " · перебили \(voice.interruptions)" : "")")
            answer.frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 26) {
                toggle(on: voice.background, icon: "record.circle", color: Theme.human, title: "запись",
                       sub: !voice.background ? "выкл" : voice.listening ? "записано \(voice.backgroundCount)" : "микрофон закрыт",
                       help: "Запись: микрофон открыт всегда, всё распознанное — в журнал фона, агенту не уходит. Вкл / выкл"
                           + (voice.lastBackground.map { "\nПоследнее: «\($0.text)»" } ?? "")) {
                    Task { await voice.toggleBackground() }
                }
                toggle(on: voice.active, icon: "sparkles", color: Theme.vera, title: "Вера",
                       sub: voice.active ? "активна" : voice.listening ? "ждёт «Привет»" : "микрофон закрыт",
                       help: "Вера: активна — каждая фраза уходит агенту; неактивна — ждёт «\(WakePhrase.shown), …». "
                           + "«Привет, Вера» сегодня: \(voice.wakes) · через \(Int(VoiceModel.wakeIdle)) с тишины — ждёт снова. ⌘L") {
                    Task { await voice.toggle() }
                }
                toggle(on: voice.speakReplies, icon: voice.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill", color: Theme.ok,
                       title: "голос", sub: voice.speakReplies ? "×\(String(format: "%.2f", voice.speed))" : "без звука",
                       help: "Озвучивать ответы агента. Вкл / выкл") {
                    voice.speakReplies.toggle()
                }
            }
            HStack(spacing: 6) {
                Text("скорость").font(.mono(7.5)).foregroundStyle(.white.opacity(0.45)).fixedSize()
                Slider(value: Binding(get: { voice.speed }, set: { voice.speed = ($0 * 20).rounded() / 20 }), in: 0.8 ... 1.5)
                    .controlSize(.mini).frame(width: 120)
                if voice.speaking {
                    Button { voice.stopSpeaking() } label: {
                        Label("замолчать", systemImage: "stop.fill").font(.mono(8.5, .semibold)).foregroundStyle(Theme.vera)
                            .padding(.horizontal, 7).padding(.vertical, 2).overlay(Capsule().stroke(Theme.vera.opacity(0.7), lineWidth: 1))
                            .fixedSize()
                    }.buttonStyle(.plain).help("Замолчать: остановить озвучку ответа")
                }
            }
            .frame(height: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func toggle(on: Bool, icon: String, color: Color, title: String, sub: String, help: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    Circle().fill(on ? color.opacity(0.85) : .white.opacity(0.05)).frame(width: 40, height: 40)
                    Circle().stroke(color.opacity(on ? 0.9 : 0.5), lineWidth: 1.2).frame(width: 40, height: 40)
                    Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(on ? .black : .white.opacity(0.6))
                }
                Text(title).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(on ? color : .white.opacity(0.65))
                Text(sub).font(.mono(7.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1).fixedSize()
            }
            .frame(width: 76)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help)
    }

    /// The MacBook conversation's last answer, here where it is heard: what it answers, and the text as it is spoken —
    /// the said part bright, the rest dim (the text goes with the voice).
    @ViewBuilder private var answer: some View {
        let items = voice.chat.transcript.items
        let asked: String? = items.last(where: { if case .user = $0.kind { return true }; return false }).flatMap {
            if case .user(let s) = $0.kind { return s.replacingOccurrences(of: "🎙 ", with: "") }; return nil
        }
        let last = items.last(where: { if case .assistant = $0.kind { return true }; return false })
        if let last, case .assistant(let raw, _) = last.kind {
            let full = SpokenReply.shown(raw)
            let said = voice.revealed[last.id]
            let bright = said ?? full
            let rest = (said != nil && full.hasPrefix(bright)) ? String(full.dropFirst(bright.count)) : ""
            VStack(spacing: 2) {
                if let asked { Text("на «\(asked)»").font(.mono(8)).foregroundStyle(.white.opacity(0.42)).lineLimit(1) }
                (Text(bright.replacingOccurrences(of: "\n", with: " ")).foregroundStyle(.white.opacity(0.92))
                 + Text(rest.replacingOccurrences(of: "\n", with: " ")).foregroundStyle(.white.opacity(0.3)))
                    .font(.system(size: 12)).lineLimit(2).multilineTextAlignment(.center)
            }
        } else {
            Text("ответов ещё не было").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
        }
    }
}

/// Vera's own music as a low strip over the browser: the track and its format, previous / play / next, the loudness
/// Vera sets now, and the library (the same as the phone's).
struct MusicPanel: View {
    let music: MacMusic
    var body: some View {
        // A window, as «Разговор»: its bar (the panel's too) with the format and «развернуть / свернуть».
        VStack(spacing: 0) {
        WindowBar(icon: "music.note", title: "Музыка", tint: Theme.vera) {
            let broken = music.library.broken.count
            Text((music.current?.format ?? "в медиатеке \(music.tracks.count) треков") + (broken > 0 ? " · не открываются \(broken)" : ""))
                .font(.mono(7.5)).foregroundStyle(broken > 0 ? Theme.warn.opacity(0.8) : .white.opacity(0.4)).lineLimit(1)
            WindowToggle(kind: .music)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))
        HStack(spacing: 14) {
            cover
            VStack(alignment: .leading, spacing: 4) {
                Text(music.current?.title ?? (music.tracks.isEmpty ? "музыки ещё нет — Вера качает" : "ничего не играет"))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(music.current == nil ? 0.5 : 0.95)).lineLimit(1)
                Text(music.current.map { t in
                        let n = music.playCount(t)
                        return ([t.artist, t.album] + [n > 0 ? "слушал \(n) \(Self.times(n))" : ""])
                            .filter { !$0.isEmpty }.joined(separator: " · ") }
                     ?? "«Вера, играй» или ▶ — «Моё любимое»")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    progress
                    controls
                }
            }
            // What the player sends out now — the echo canceller's reference; the microphone's spectrograms show how
            // much of it came back and what was left.
            Spectrogram(label: "ИГРАЕТ", columns: { SpectrumTrace.played.recent(5.5).map { ($0.t, $0.bands) } },
                        live: music.playing, empty: "не играет", scale: false)
                .frame(width: 190)
                .help("Что играет плеер Веры, 0–8 кГц за последние 5 с — это и вычитается из микрофона")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .help(music.problem ?? "Музыка Веры — та же медиатека, что на iPhone; громкость ведёт сама Вера")
    }

    /// The cover, or a dark square with a note when there is none (nothing playing, a file without art).
    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Theme.vera.opacity(0.35), Theme.vera.opacity(0.08)],
                                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "music.note").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            if let cover = music.cover {
                Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(width: 64, height: 64)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    /// Played / total and the line between, live while it plays; under it what Vera does with the loudness.
    private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
                SeekBar(music: music)
                Text(music.playing ? "громкость \(Int((music.level * music.gain * 100).rounded()))% — ведёт Вера"
                     : "ждёт «Привет, Вера» 100% · слушает 15% · говорит 10%")
                    .font(.mono(7.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            button("backward.fill", "предыдущий") { music.previous() }
            Button { music.toggle() } label: {
                ZStack {
                    Circle().fill(Theme.vera.opacity(music.playing ? 0.9 : 0.75)).frame(width: 34, height: 34)
                    Image(systemName: music.playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85)).offset(x: music.playing ? 0 : 1)
                }
            }.buttonStyle(.plain).help(music.playing ? "пауза" : "играть")
            button("forward.fill", "следующий") { music.next() }
            likeButton
            Button { music.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(music.shuffling ? Theme.vera : .white.opacity(0.4)).frame(width: 26, height: 26)
            }.buttonStyle(.plain).help(music.shuffling ? "случайно — вкл" : "случайно — выкл")
        }
    }

    /// ♥ of the current track (the same as in the library): hidden for files without a Yandex id.
    private var likeButton: some View {
        let cur = music.current
        let on = cur.map { music.isLiked($0) } ?? false
        let noId = cur?.yandexId == nil
        return Button { if let cur { music.toggleLike(cur) } } label: {
            Image(systemName: on ? "heart.fill" : "heart").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.vera : .white.opacity(0.4)).frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(noId)
        .opacity(noId ? 0 : 1)
        .help(on ? "убрать из «Мне нравится»" : "в «Мне нравится»")
    }

    /// 2 → «раза», 5 → «раз».
    static func times(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        return (2...4).contains(d) && !(12...14).contains(h) ? "раза" : "раз"
    }

    /// 207 → «3:27».
    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return "\(t / 60):" + String(format: "%02d", t % 60)
    }

    private func button(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                .frame(width: 26, height: 26)
        }.buttonStyle(.plain).help(help)
    }
}

/// Vera's browser, right of the music: open or closed, its tabs, and the buttons — unfold it over the board (the layer's
/// panel, from this card), fold it back, and its own Chromium window. Hermes works in this window; the owner finishes what is his (CAPTCHA, «Откликнуться»).
struct BrowserPanel: View {
    let browser: MacBrowser
    /// The link to the core on the server (its port and `mac_browser` requests); nil in snapshots of the kit.
    var bridge: BrowserBridge? = nil
    /// Hermes' tool for this window (plugin vera-mac): today's calls, from the pulse.
    var tool: PulseStats.ToolStat? = nil
    /// Hermes working in the page (browser_exec), today.
    var pageTool: PulseStats.ToolStat? = nil
    /// The pulse: Hermes' browser steps (names, durations, statuses — never what was typed) and what runs now.
    var pulse: PulseState? = nil
    /// The Mac's other hand: the owner's shorts (plugin vera-mac, mac_video) — one line, what it does now.
    var video: VideoBridge? = nil
    var videoTool: PulseStats.ToolStat? = nil
    @Environment(\.overlayLayer) private var layer
    var body: some View {
        // A window, as «Разговор»: the bar its panel has too, «развернуть / свернуть» at the right, before it its own
        // Chromium window.
        VStack(spacing: 0) {
        WindowBar(icon: "globe", title: "Браузер", tint: Theme.vera) {
            Circle().fill(browser.running ? Theme.ok : .white.opacity(0.25)).frame(width: 6, height: 6)
            if layer != nil {
                button("macwindow", "окно браузера — показать отдельно") { "show" }
                WindowToggle(kind: .browser)
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))
        HStack(alignment: .top, spacing: 14) {
        VStack(alignment: .leading, spacing: 6) {
            Text(browser.running ? "открыт · вкладок \(pages.count)" : "закрыт · вход на сайты сохранён")
                .font(.mono(8)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            if browser.running {
                // Hermes' tab first: the page it is attached to now (the relay saw its DevTools request).
                ForEach(pages.sorted { hermesHere($0) && !hermesHere($1) }.prefix(5)) { t in
                    HStack(spacing: 4) {
                        if hermesHere(t) { Circle().fill(Theme.hermes).frame(width: 5, height: 5).help("Hermes работает в этой вкладке") }
                        Text(t.title.isEmpty ? t.url : t.title).font(.system(size: 10.5))
                            .foregroundStyle(hermesHere(t) ? Theme.hermes : .white.opacity(0.85)).lineLimit(1)
                    }
                }
            } else {
                Text("Вера заполняет здесь формы, капчу и последнюю кнопку жмёшь ты").font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45)).lineLimit(3)
            }
            Spacer(minLength: 0)
            if layer == nil {
                HStack(spacing: 10) {
                    button(browser.running ? "macwindow.on.rectangle" : "play.fill", browser.running ? "показать" : "открыть", big: true) { "show" }
                    button("minus", "свернуть") { "hide" }.disabled(!browser.running)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        Rectangle().fill(.white.opacity(0.08)).frame(width: 1).frame(maxHeight: .infinity)
        // What Hermes does here: now, its last steps, today's count, the core's link, the Mac's other hand.
        VStack(alignment: .leading, spacing: 6) {
            Text("HERMES ЗДЕСЬ").font(.mono(7.5, .bold)).tracking(1.1).foregroundStyle(Theme.hermes.opacity(0.8))
            if let now = nowLine {
                Text(now.text).font(.mono(7.5)).foregroundStyle(now.yours ? Theme.vera : Theme.hermes).lineLimit(1)
            }
            let recent = recentSteps
            if !recent.isEmpty {
                // Hermes' last steps here, oldest → newest: width by duration, red — failed.
                HStack(spacing: 2) {
                    ForEach(recent.indices, id: \.self) { i in
                        let e = recent[i]
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(e.status == "error" ? Theme.warn : Theme.hermes.opacity(e.name == "mac_browser" ? 0.5 : 0.85))
                            .frame(width: max(3, min(12, CGFloat(log2(max(1, (e.durationMs ?? 0) / 100))) * 2 + 3)), height: 6)
                            .help("\(e.name ?? "?") · \(Format.ms(e.durationMs ?? 0))\(e.status == "error" ? " · ошибка" : "")")
                    }
                }
            }
            let steps = (pageTool?.calls ?? 0) + (tool?.calls ?? 0)
            let errors = (pageTool?.errors ?? 0) + (tool?.errors ?? 0)
            let last = max(pageTool?.lastAt ?? 0, tool?.lastAt ?? 0)
            Text(steps == 0 ? "Hermes сегодня не заходил"
                 : "Hermes: \(pageTool?.calls ?? 0) в странице, \(tool?.calls ?? 0) окно\(errors > 0 ? ", ✕\(errors)" : "") · \(Format.ago(last, now: Date()))")
                .font(.mono(7.5)).foregroundStyle(errors > 0 ? Theme.warn : .white.opacity(0.5)).lineLimit(1)
            if let state = bridge?.state {
                let file = bridge?.lastFile.map { " · \($0.line) \(Format.ago($0.at.timeIntervalSince1970, now: Date()))" } ?? ""
                Text("ядро: \(state)\(file)")
                    .font(.mono(7.5)).foregroundStyle(state.hasPrefix("на связи") ? .white.opacity(0.5) : Theme.warn).lineLimit(2)
            } else {
                Text("Вере: «открой / спрячь / закрой браузер»").font(.mono(7.5)).foregroundStyle(.white.opacity(0.42)).lineLimit(2)
            }
            if let video {
                HStack(spacing: 5) {
                    Image(systemName: "film").font(.system(size: 8.5)).foregroundStyle(video.busy == nil ? .white.opacity(0.45) : Theme.vera)
                    Text(video.busy.map { "монтаж: \($0)…" } ?? "монтаж · ~/Movies/Шортсы Веры" + (videoTool.map { " · сегодня \($0.calls)" } ?? ""))
                        .font(.mono(7.5)).foregroundStyle(video.busy == nil ? .white.opacity(0.45) : Theme.vera).lineLimit(1)
                }
                .help("Вторая рука Мака: Вера на ядре просит смонтировать шортс из записи в ~/Movies/Шортсы Веры — расшифровка с таймингами, склейка, кадр 9:16, субтитры; готовое — в «готовые»")
            }
            if let studio = video?.studio {
                HStack(spacing: 5) {
                    Image(systemName: "paintpalette").font(.system(size: 8.5)).foregroundStyle(Theme.vera)
                    Text("студия: \(studio)").font(.mono(7.5)).foregroundStyle(Theme.vera).lineLimit(1)
                }
                .help("Студия Мака: шортс по проекту Hermes — картинки FLUX.2 klein, голоса героев Qwen3-TTS, сборка ffmpeg; готовое — в «готовые»")
            }
        }
        .frame(width: 270, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(10)
        }
        .help("Браузер Веры: свой профиль (вход сохраняется), цвета Веры; Hermes работает в нём через порт 9333 на этом Маке; ядро на сервере — тем же портом через своё подключение к Маку")
    }

    private var pages: [MacBrowser.Tab] { browser.tabs.filter { !$0.url.hasPrefix("devtools") } }

    private func hermesHere(_ t: MacBrowser.Tab) -> Bool { bridge?.hermesPages.contains(t.id) == true }

    static func isBrowserTool(_ name: String?) -> Bool { name.map { $0.hasPrefix("browser") || $0 == "mac_browser" } ?? false }

    /// The last browser steps of today, from the pulse.
    private var recentSteps: [PulseEvent] {
        guard let pulse else { return [] }
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return Array(pulse.events.filter { $0.kind == "tool.end" && $0.ts >= day && Self.isBrowserTool($0.name) }.suffix(12))
    }

    /// What goes on now: Hermes in a browser tool (since when), or waiting for the owner right after browsing.
    private var nowLine: (text: String, yours: Bool)? {
        guard let pulse else { return nil }
        let now = Date().timeIntervalSince1970
        if let r = pulse.stats.running.values.filter({ $0.kind == "tool" && Self.isBrowserTool($0.name) }).min(by: { $0.since < $1.since }) {
            return ("сейчас: \(r.name) · \(Int(max(0, now - r.since))) с", false)
        }
        let lastBrowse = recentSteps.last?.ts ?? 0
        if now - lastBrowse < 600, let h = pulse.stats.running.values.first(where: { $0.kind == "human" }) {
            return ("ждёт тебя: \(h.name) · \(Int(max(0, now - h.since))) с", true)
        }
        return nil
    }

    private func button(_ icon: String, _ help: String, big: Bool = false, _ action: @escaping () -> String) -> some View {
        Button { let a = action(); Task { _ = await browser.act(a) } } label: {
            Image(systemName: icon).font(.system(size: big ? 15 : 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                .frame(width: big ? 30 : 22, height: 24)
        }.buttonStyle(.plain).help(help)
    }
}

/// The sphere of the «Ответ» tile (VeraKit), small: it rests, and while Vera speaks it follows the loudness of her real
/// voice now (the peaks of the Silero sentence sounding, as the ring reads them). Her state is written under it.
struct AnswerSphere: View {
    let voice: VoiceModel
    var body: some View {
        let _ = voice.mouthTick
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !voice.speaking)) { ctx in
            let now = ctx.date.timeIntervalSince1970
            let energy = voice.mouthTrace.lazy.compactMap { clip -> Float? in
                guard now >= clip.start, now <= clip.start + clip.seconds, !clip.peaks.isEmpty else { return nil }
                return clip.peaks[min(clip.peaks.count - 1, Int((now - clip.start) / clip.seconds * Double(clip.peaks.count)))]
            }.first ?? 0
            VStack(spacing: 0) {
                // The phone's look (Ride.swift: crisp dots, glow 1.7, warp 0.2), finer here (owner, 2026-12-02): smaller
                // dots and more of them, so the sphere reads as a cloud, not as beads.
                ParticleSphere(speaking: voice.speaking, voiceEnergy: Double(min(1, energy * 1.6)), particles: 1800, glow: 1.7,
                               dotScale: 10, warp: 0.2, crisp: true, sizeSpread: 0, edge: 2,
                               frontOnly: true)
                Text(!voice.speakReplies ? "без звука" : voice.speaking ? "говорю" : voice.chat.busy ? "думаю" : voice.listening ? "слушаю" : "молчу")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(voice.speaking ? Theme.vera : .white.opacity(0.55))
            }
        }
    }
}

/// The ring: 72 bars around a circle — the last 1.4 s of Vera's real voice outline, newest at the top, going round.
/// Silent when she is silent; the centre says «говорю», «молчу» or «без звука».
struct VoiceRing: View {
    let voice: VoiceModel
    var body: some View {
        let _ = voice.mouthTick
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !voice.speaking)) { ctx in
            Canvas { g, size in
                let now = ctx.date.timeIntervalSince1970
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let inner = size.width * 0.30, outerMax = size.width * 0.49
                g.stroke(Path(ellipseIn: CGRect(x: c.x - outerMax, y: c.y - outerMax, width: outerMax * 2, height: outerMax * 2)),
                         with: .color(Theme.vera.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                let bars = 72, window = 1.4
                for k in 0..<bars {
                    let t = now - window * Double(k) / Double(bars)
                    var v: Float = 0
                    for clip in voice.mouthTrace where t >= clip.start && t <= clip.start + clip.seconds {
                        let idx = Int((t - clip.start) / clip.seconds * Double(clip.peaks.count))
                        if idx >= 0 && idx < clip.peaks.count { v = clip.peaks[idx] }
                    }
                    let a = -Double.pi / 2 + Double(k) / Double(bars) * 2 * .pi
                    let len = 3 + CGFloat(min(1, v * 1.6)) * (outerMax - inner - 4)
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a)))
                    p.addLine(to: CGPoint(x: c.x + (inner + len) * cos(a), y: c.y + (inner + len) * sin(a)))
                    g.stroke(p, with: .color(Theme.vera.opacity(v > 0 ? 0.95 : 0.25)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                }
                g.fill(Path(ellipseIn: CGRect(x: c.x - inner + 4, y: c.y - inner + 4, width: (inner - 4) * 2, height: (inner - 4) * 2)),
                       with: .color(Theme.background))
                g.stroke(Path(ellipseIn: CGRect(x: c.x - inner + 4, y: c.y - inner + 4, width: (inner - 4) * 2, height: (inner - 4) * 2)),
                         with: .color(Theme.vera.opacity(voice.speaking ? 0.9 : 0.4)), lineWidth: 1.6)
                let label = !voice.speakReplies ? "без звука" : (voice.speaking ? "говорю" : "молчу")
                g.draw(Text(label).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(voice.speaking ? Theme.vera : .white.opacity(0.55)), at: c)
            }
        }
    }
}

/// «MacBook» — everything the laptop hears and reads, as Vera 2's «Органы чувств»: on top the voice answer
/// (what Vera says — the ring and the text as it is spoken), under a divider the request side: the chat (typing goes
/// into the main conversation), then the microphone (a round button for background listening, echo cancellation,
/// level against the threshold, the live spectrogram), then the analyzers as cards in a column — Silero VAD
/// (the fast path), Smart Turn (asks in the background), recognition as one card (GigaAM v4),
/// each with its latest output and numbers. Sound reaches them in parallel along the bus on the left
/// (the scheme's lines). Positions are fixed: the scheme's lines run to these cards.
struct EarsTile<Chat: View, Buttons: View, Memory: View>: View {
    let voice: VoiceModel
    let footer: String
    /// What hears, from the box's lock: sherpa-onnx and the models.
    var versions = ""
    /// What speaks, from the box's lock: the voice model and what runs it. Shown in the top «ответ» section.
    var mouthVersions = ""
    @ViewBuilder var chat: () -> Chat
    @ViewBuilder var buttons: () -> Buttons
    /// «Память Мака» — what Vera keeps on this Mac, inside the Mac's tile (as the core's memory is inside Vera-core).
    @ViewBuilder var memory: () -> Memory
    /// The board, for the «команды ▸» popover.
    var commandsBoard: BoardModel? { voice.chat.board }

    /// Card frames inside the tile (the scheme adds the tile's origin for its lines). The top «ответ» section holds
    /// the voice answer; under the divider the request side: two inputs on top — the
    /// microphone and the input line. Under them the analyzers in the order the sound goes through them: the VAD and,
    /// on its silence, Smart Turn side by side; recognition as one card (GigaAM v4) with what is heard
    /// now, fed by the microphone in parallel and told by both where the phrase begins and ends.
    /// The whole width of the MacBook's band. The top row, left to right: the microphone and the input line (what the
    /// Mac hears and reads), then the answer with Vera's sphere in the middle of the tile, the music and the browser.
    /// Under it the analyzers in one band, in the order the sound goes through them — Silero VAD, on its silence
    /// Smart Turn, then recognition (GigaAM v4) — and at the right
    /// end «Память Мака». The sound runs from the microphone down the bus and along the lane under the VAD.
    static var pad: CGFloat { 22 }
    static var width: CGFloat { 1620 }
    static var inner: CGFloat { width - 2 * pad }
    static var rowTop: CGFloat { 52 }
    /// The top row: on the left the microphone (a low strip) over the conversation, in the middle Vera's sphere with
    /// the voice's switches, on the right the music (a low strip) over the browser.
    static var topH: CGFloat { 320 }
    static var leftW: CGFloat { 560 }
    static var centerW: CGFloat { 344 }
    static var mic: CGRect { CGRect(x: pad, y: rowTop, width: leftW, height: musicH) }
    static var chatCard: CGRect { CGRect(x: pad, y: mic.maxY + 10, width: leftW, height: topH - musicH - 10) }
    /// The sphere's column runs down to the bottom of «Уши» and «Память Мака»: «Уши» are only as wide as the
    /// conversation, so the sphere has the whole height.
    static var center: CGRect { CGRect(x: mic.maxX + 16, y: rowTop, width: centerW, height: bandTop + bandH - rowTop) }
    /// The player: a card with the cover, the track, its progress and the buttons; the browser takes the rest.
    static var musicH: CGFloat { 140 }
    static var music: CGRect { CGRect(x: center.maxX + 16, y: rowTop, width: pad + inner - center.maxX - 16, height: musicH) }
    static var browser: CGRect { CGRect(x: music.minX, y: music.maxY + 10, width: music.width, height: topH - musicH - 10) }
    /// Under the top row: «Уши» (the analyzers in one low strip) under the conversation and the sphere, «Память Мака»
    /// under the browser.
    static var bandTop: CGFloat { rowTop + topH + 16 }
    static var bandH: CGFloat { 86 }
    static var ears: CGRect { CGRect(x: pad, y: bandTop, width: leftW, height: bandH) }
    static var memory: CGRect { CGRect(x: music.minX, y: bandTop, width: music.width, height: bandH) }
    /// «Дела» — the owner's inbox, under the analyzers across the whole width: answered right here, not inside the core.
    static var cases: CGRect { CGRect(x: pad, y: bandTop + bandH + 20, width: inner, height: MacCasesRow.height) }
    /// The tile's height: the band, «Дела», the versions line and the bottom padding.
    static var height: CGFloat { cases.maxY + 32 + pad }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 8) {
                // A Mac window's title bar: the three lights, then the name (the pink dot — listening — after them).
                HStack(spacing: 6) {
                    ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                             Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                        Circle().fill(c.opacity(0.85)).frame(width: 10, height: 10)
                    }
                }
                .padding(.trailing, 6)
                Circle().fill(voice.listening ? Theme.vera : Theme.vera.opacity(0.5)).frame(width: 9, height: 9)
                Text("MacBook").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                Spacer()
                buttons()
                if let load = voice.chat.board.macLoad {
                    let t = MacLoad.text(load)
                    HStack(spacing: 10) {
                        meter("CPU", t.cpu, load.cpuBusy / Double(max(load.cores, 1)))
                        meter("MEM", t.mem, Double(load.memoryUsed) / Double(max(load.memoryTotal, 1)))
                    }
                    .help("Весь Мак: занято ядер из всех и память в работе из всей (как «Использовано памяти» в Мониторинге системы)")
                }
            }
            .frame(width: Self.inner).offset(x: Self.pad, y: 16)
            micCard.slot("Микрофон", Self.mic.size).offset(x: Self.mic.minX, y: Self.mic.minY)
            chat().slot("Разговор", Self.chatCard.size).offset(x: Self.chatCard.minX, y: Self.chatCard.minY)
            VoiceCenter(voice: voice).slot("Ответ", Self.center.size)
                .offset(x: Self.center.minX, y: Self.center.minY)
            Self.window(MusicPanel(music: voice.music))
                .overlaySource(.music)
                .slot("Музыка", Self.music.size).offset(x: Self.music.minX, y: Self.music.minY)
            Self.window(BrowserPanel(browser: voice.browser, bridge: voice.browserBridge, tool: voice.chat.board.pulse.stats.tools["mac_browser"],
                                   pageTool: voice.chat.board.pulse.stats.tools["browser_exec"], pulse: voice.chat.board.pulse,
                                   video: voice.videoBridge, videoTool: voice.chat.board.pulse.stats.tools["mac_video"]))
                .overlaySource(.browser)
                .slot("Браузер", Self.browser.size).offset(x: Self.browser.minX, y: Self.browser.minY)
            memory().slot("Память Мака", Self.memory.size)
                .offset(x: Self.memory.minX, y: Self.memory.minY)
            earsStrip.slot("Уши", Self.ears.size).offset(x: Self.ears.minX, y: Self.ears.minY)
            MacCasesRow(cases: voice.chat.board.cases).overlaySource(.cases)
                .slot("Дела", Self.cases.size)
                .offset(x: Self.cases.minX, y: Self.cases.minY)
            if !versions.isEmpty {
                Text("в коробке: \([versions, mouthVersions].filter { !$0.isEmpty }.joined(separator: " · "))").font(.mono(7.5)).foregroundStyle(.white.opacity(0.35)).lineLimit(1)
                    .frame(width: Self.inner, alignment: .leading)
                    .offset(x: Self.pad, y: Self.cases.maxY + 8)
            }
            // The Mac's voice commands (no Hermes, no meaning) — the whole table behind «▸», as the iPhone's.
            HStack(spacing: 6) {
                Text("голосом: «\(WakePhrase.shown)» — Вера активна · «Вера, играй / стоп / дальше / тише» — музыка · перебить — заговори громче порога, ⌘L или «замолчать»")
                    .font(.mono(7.5)).foregroundStyle(Theme.vera.opacity(0.75)).lineLimit(1).fixedSize()
                // The answers to Vera's own questions — always in sight (the whole lists behind «▸»).
                Text("ОТВЕТЫ ВЕРЕ").font(.mono(7.5, .bold)).foregroundStyle(Theme.ok.opacity(0.85)).padding(.leading, 10).fixedSize()
                Text("«Рассказать?» — да / потом · разрешение — да / нет")
                    .font(.mono(7.5)).foregroundStyle(Theme.ok.opacity(0.75)).lineLimit(1)
                    .help("Да: \(MacCommandsTile.answers.summaryYes)\nПотом: \(MacCommandsTile.answers.summaryLater)\nРазрешить: \(MacCommandsTile.answers.approvalYes)\nЗапретить: \(MacCommandsTile.answers.approvalNo)")
                Spacer(minLength: 4)
                Text("команды").font(.mono(8, .semibold)).foregroundStyle(.white.opacity(0.55))
                if let board = commandsBoard { InfoButton(part: .macCommands, model: board, voice: voice, color: Theme.vera) }
            }
            .frame(width: Self.inner, alignment: .leading)
            .offset(x: Self.pad, y: Self.cases.maxY + 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .top) {
            // The title bar: a lighter band with a hairline under it, as a Mac window has.
            VStack(spacing: 0) {
                Rectangle().fill(.white.opacity(0.035)).frame(height: 42)
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
        }
        .background(Theme.contourFill, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.vera.opacity(0.8), lineWidth: 1.6))
    }

    /// A card that unfolds into a panel (the music, the browser), drawn as a window like «Разговор»: a thin solid line.
    static func window<C: View>(_ content: C) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.vera.opacity(0.7), lineWidth: 1))
    }

    /// A card of ours in the top row: Vera's dashed contour.
    static func card<C: View>(_ content: C) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.vera.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: Theme.ourDash)))
    }

    /// «CPU 2,4/10»: the value, tinted by how full it is.
    private func meter(_ label: String, _ value: String, _ share: Double) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.mono(8, .semibold)).foregroundStyle(.white.opacity(0.45))
            Text(value).font(.mono(9, .semibold)).foregroundStyle(share > 0.85 ? Theme.warn : share > 0.6 ? Theme.llm : Theme.ok)
        }
    }

    /// The microphone as a low strip over the conversation: its state, the live spectrogram and the threshold. Its
    /// switches (recording, Vera) are under the sphere.
    private var micCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Микрофон").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.95)).fixedSize()
                Circle().fill(voice.echoCancelling == true ? Theme.ok : Theme.warn).frame(width: 6, height: 6)
                    .help(voice.echoCancelling == true ? "Эхо Веры вычитается" : "Эхо не вычитается")
                Text(voice.listening && voice.speaking ? "Вера говорит — перебьёшь громче порога" : state).font(.mono(7.5))
                    .foregroundStyle(.white.opacity(0.5)).lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                ThresholdLine(voice: voice).frame(width: 230)
            }
            MicSpectrogram(voice: voice).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.vera.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: Theme.ourDash)))
    }

    private var state: String {
        voice.listening ? "открыт · \(OrganismBoard.db(Loudness.decibels(voice.level))) дБ" : "закрыт"
    }

    /// «Уши» — the three analyzers in one low strip, in the order the sound goes through them: Silero VAD (speech or
    /// silence), Smart Turn (is the phrase finished) and GigaAM v4 (what is heard). A segment glows while it works
    /// now; its thresholds and numbers are in its tooltip.
    private var earsStrip: some View {
        let _ = voice.liveTick
        let now = Date()
        let flows = voice.chat.board.flows
        func recent(_ cs: [FlowChannel], _ s: Double = 1.5) -> Bool {
            cs.contains { c in flows.last(c).map { now.timeIntervalSince($0) < s } ?? false }
        }
        let vadOn = voice.listening && voice.hearing
        let turnOn = voice.listening && (voice.holding || recent([.turnJudge, .judgeToEars]))
        let gigaOn = voice.listening && (!voice.partial.isEmpty || recent([.micToEars, .earsMerge]))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "ear").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.session)
                Text("Уши").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                Spacer()
                Text("фраз \(voice.phrases)").font(.mono(7.5)).foregroundStyle(.white.opacity(0.45))
            }
            HStack(spacing: 8) {
                // First on the sound's way: Vera's own music taken out of the microphone (SpeexDSP, VeraEars/Echo).
                let echo = EchoCanceller.live
                let echoOn = voice.listening && echo.active && now.timeIntervalSince(echo.at) < 3
                segment("Эхо", on: echoOn, color: Theme.vera, width: 104,
                        help: "SpeexDSP 1.2.1 — вычитает из микрофона то, что играет сама Вера: её музыку и её голос (плееры отдают ушам то, что звучит)."
                            + (echoOn ? String(format: " Музыка в микрофоне %.0f дБ → осталось %.0f дБ", echo.heardDB, echo.leftDB)
                                        + (echo.delayMs.map { " · задержка \($0) мс" } ?? "") : " Сейчас ничего её не звучит — микрофон как есть.")) {
                    Text(echoOn ? String(format: "−%.0f дБ", max(0, echo.heardDB - echo.leftDB)) : "тихо")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(echoOn ? Theme.vera : .white.opacity(0.5)).fixedSize()
                }
                segment("Silero VAD", on: vadOn, color: Theme.ok, width: 130,
                        help: "Silero VAD — речь или тишина. Речь ≥ \(Self.num(EarsTuning.vadThreshold)) · тишина < \(Self.num(EarsTuning.vadNegative)) · от \(Self.num(EarsTuning.minSpeech)) с · конец \(Self.num(voice.smartTurn ? EarsTuning.silenceWithTurn : EarsTuning.silenceWithoutTurn)) с · запас \(Self.num(EarsTuning.preroll)) с") {
                    vadBars
                    Text(!voice.listening ? "выключен" : voice.hearing ? "речь" : "тишина")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(vadOn ? Theme.ok : .white.opacity(0.5)).fixedSize()
                }
                segment("Smart Turn", on: turnOn, color: Theme.human, width: 118,
                        help: "Smart Turn — закончена ли фраза. Закончена ≥ \(Int(EarsTuning.turnFinishedAt * 100)) % · иначе ждёт до \(Self.num(EarsTuning.turnHold)) с · слушает последние \(EarsTuning.turnWindow) с") {
                    turnBody
                }
                segment("GigaAM v4", on: gigaOn, color: Theme.session, width: nil,
                        help: (voice.comparison[EarsEngine.gigaam.rawValue].map { "фраз \($0.phrases) · первые слова \($0.avgFirstPartialMs.map { "\($0) мс" } ?? "—") · дочитывает \($0.avgDecodeMs) мс · " } ?? "")
                            + (voice.streaming ? "потоком, заглядывает на 0,64 с" : "перечитывает фразу каждые 0,5 с")) {
                    Text(voice.partial.isEmpty ? (voice.lastHeard.map { "«\($0)»" } ?? (voice.listening ? "ждёт речь" : "микрофон выключен")) : "«\(voice.partial)»")
                        .font(.system(size: 12.5)).foregroundStyle(gigaOn ? .white.opacity(0.95) : .white.opacity(0.5)).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.session.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: Theme.ourDash)))
    }

    /// One analyzer in the strip: its name and dot, then what it says now; lit (tint, stroke, glow) while it works.
    private func segment<C: View>(_ name: String, on: Bool, color: Color, width: CGFloat?, help: String,
                                  @ViewBuilder _ content: () -> C) -> some View {
        // The name on top, what it says under it: the strip is only as wide as the conversation.
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(on ? color : .white.opacity(voice.listening ? 0.3 : 0.15)).frame(width: 6, height: 6)
                Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(on ? color : .white.opacity(0.75)).fixedSize()
            }
            HStack(spacing: 6) { content() }
        }
        .padding(.horizontal, 9)
        .frame(width: width, height: 50, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .background(color.opacity(on ? 0.14 : 0.03), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(on ? 0.9 : 0.25), lineWidth: on ? 1.4 : 1))
        .shadow(color: color.opacity(on ? 0.6 : 0), radius: on ? 8 : 0)
        .animation(.easeOut(duration: 0.25), value: on)
        .help(help)
    }

    /// The last 4 seconds of sound as bars: height — loudness, green — the VAD says speech.
    private var vadBars: some View {
        let now = Date().timeIntervalSince1970
        let span = 4.0, n = 24
        var bars = [(v: Float, speech: Bool)?](repeating: nil, count: n)
        for p in voice.micTrace where p.t > now - span {
            let i = min(n - 1, max(0, Int((p.t - (now - span)) / span * Double(n))))
            let b = bars[i]
            bars[i] = (max(b?.v ?? 0, p.v), (b?.speech ?? false) || p.speech)
        }
        return HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<n, id: \.self) { i in
                let b = bars[i]
                let h = b.map { CGFloat(min(1, max(0, (Loudness.decibels($0.v) + 60) / 50))) } ?? 0
                Capsule().fill(b?.speech == true ? Theme.ok.opacity(0.85) : .white.opacity(b == nil ? 0.08 : 0.25))
                    .frame(maxWidth: .infinity).frame(height: max(2, h * 20))
            }
        }
        .frame(height: 20, alignment: .bottom)
    }

    /// Smart Turn: the last estimate and the last eight (green — finished, orange — maybe, red — goes on).
    @ViewBuilder private var turnBody: some View {
        let history = voice.turnHistory
        let color: (Double) -> Color = { p in p >= 0.9 ? Theme.ok : p >= 0.5 ? Theme.warn : Theme.bad }
        if !voice.smartTurn {
            Text("нет в сборке").font(.mono(8)).foregroundStyle(.white.opacity(0.45))
        } else if let last = voice.lastTurn {
            Text("\(Int((last.probability * 100).rounded()))%").font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(color(last.probability)).fixedSize()
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<8, id: \.self) { slot in
                    let k = slot - (8 - history.count)
                    if k >= 0 {
                        Capsule().fill(color(history[k]).opacity(0.8)).frame(width: 4).frame(height: 2 + 14 * CGFloat(min(1, max(0, history[k]))))
                    } else {
                        Capsule().fill(.white.opacity(0.08)).frame(width: 4, height: 2)
                    }
                }
            }
            .frame(height: 16, alignment: .bottom)
        } else {
            Text("оценок нет").font(.mono(8)).foregroundStyle(.white.opacity(0.42))
        }
    }

    /// 0.25 → «0,25», 20 → «20».
    static func num<T: BinaryFloatingPoint>(_ x: T) -> String {
        let v = (Double(x) * 100).rounded() / 100
        return (v == v.rounded() ? String(Int(v)) : String(v)).replacingOccurrences(of: ".", with: ",")
    }
}

/// The threshold of background listening as one line: level now (pink), the threshold (white), the last phrase
/// (green), and the slider to move the threshold.
struct ThresholdLine: View {
    @Bindable var voice: VoiceModel
    private static let range: ClosedRange<Double> = -70 ... -15
    var body: some View {
        HStack(spacing: 6) {
            Text("порог").font(.mono(8)).foregroundStyle(.white.opacity(0.5))
            ZStack {
                Canvas { g, size in
                    func x(_ db: Double) -> CGFloat {
                        CGFloat((min(max(db, Self.range.lowerBound), Self.range.upperBound) - Self.range.lowerBound)
                                / (Self.range.upperBound - Self.range.lowerBound)) * size.width
                    }
                    let y = size.height / 2 - 2
                    g.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: 4), cornerRadius: 2), with: .color(.white.opacity(0.08)))
                    if voice.listening {
                        let lv = Loudness.decibels(voice.level)
                        g.fill(Path(roundedRect: CGRect(x: 0, y: y, width: x(lv), height: 4), cornerRadius: 2),
                               with: .color(lv >= voice.thresholdDB ? Theme.human : Theme.human.opacity(0.4)))
                    }
                    if let l = voice.lastLoudness { g.fill(Path(CGRect(x: x(l.db) - 1, y: y - 4, width: 2, height: 12)), with: .color(Theme.ok)) }
                }
                Slider(value: Binding(get: { voice.thresholdDB }, set: { voice.thresholdDB = $0.rounded() }), in: Self.range)
                    .controlSize(.mini).opacity(0.9)
            }
            Text("\(OrganismBoard.db(voice.thresholdDB)) дБ").font(.mono(8)).foregroundStyle(.white.opacity(0.7)).frame(width: 42, alignment: .trailing)
        }
        .frame(height: 18)
        .help("Порог перебивания: громче него голос перебивает Веру, пока она говорит в режиме ожидания. Розовое — уровень сейчас, зелёная черта — громкость последней фразы, ползунок — порог")
    }
}

/// Played / total with the line between, live; click or drag the line to move in the track (the board's player and
/// the library's).
struct SeekBar: View {
    let music: MacMusic
    @State private var dragging: Double?

    var body: some View {
        TimelineView(.every(1)) { _ in
            let total = music.current?.seconds ?? 0
            let at = dragging ?? (music.current == nil ? 0 : min(total, music.position))
            HStack(spacing: 6) {
                Text(MusicPanel.clock(at)).font(.mono(8)).foregroundStyle(.white.opacity(0.55)).frame(width: 30, alignment: .leading)
                GeometryReader { g in
                    let x = total > 0 ? g.size.width * CGFloat(at / total) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.1)).frame(height: 3)
                        Capsule().fill(Theme.vera.opacity(0.85)).frame(width: x, height: 3)
                        Circle().fill(Theme.vera).frame(width: dragging == nil ? 7 : 10, height: dragging == nil ? 7 : 10)
                            .offset(x: x - (dragging == nil ? 3.5 : 5))
                            .opacity(music.current == nil ? 0 : 1)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard total > 0 else { return }
                            dragging = min(max(0, Double(v.location.x / g.size.width)), 1) * total
                        }
                        .onEnded { _ in
                            if let d = dragging { music.seek(to: d) }
                            dragging = nil
                        })
                }
                .frame(height: 12)
                .help("перемотка — нажми или потяни")
                Text(MusicPanel.clock(total)).font(.mono(8)).foregroundStyle(.white.opacity(0.55)).frame(width: 30, alignment: .trailing)
            }
        }
    }
}
