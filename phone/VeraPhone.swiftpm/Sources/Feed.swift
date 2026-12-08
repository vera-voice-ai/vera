import AVFoundation
import HermesBridge
import Observation
import SwiftUI
import UIKit

/// «Лента» — probes of a frame the studio made at night on the Mac (tool mac_studio `probes`), watched here like a feed
/// of shorts: one clip a screen, swipe up for the next; «нравится» / «не то» and, if he wants, his words — spoken (the
/// phone's own ears) or typed. The clips and the answers live in the core (plugin vera-mac: `feed_list`, `feed_get`,
/// `feed_answer`); a clip is fetched once and kept in Documents/Feed. Hermes reads the answers and learns his taste.
/// A working set of about ten: what he answered comes back changed (a «переделка» with what he said) or goes; «ок» —
/// the frame is finished (a short is built around it). «сформировать» runs the feed's cron now (`feed_make`).
@MainActor @Observable
final class Feed {
    struct Item: Identifiable, Equatable {
        let id: String, batch: String, n: Int, total: Int
        let line: String, note: String, length: Double, size: Int
        var choice: String, text: String
        /// A new version of a probe he answered, and what he said of that one.
        var redo = false, said = ""
        /// Shots in this probe: more than one — a scene with transitions.
        var shots = 1
    }

    private(set) var items: [Item] = []
    private(set) var problem: String?
    private(set) var loading = false
    /// Clips on the phone, and how far the ones on their way are (0…1).
    private(set) var ready: Set<String> = []
    private(set) var progress: [String: Double] = [:]
    /// The core's bulk road (DirectCore.bulkCall); nil — not set up.
    @ObservationIgnored var core: ((String, [String: JSONValue]) async -> JSONValue?)?
    @ObservationIgnored private var fetching: Set<String> = []

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "Feed")
    }

    func local(_ id: String) -> URL { Self.folder.appending(path: id + ".mp4") }

    func refresh() async {
        guard let core, !loading else { return }
        loading = true; defer { loading = false }
        guard let r = await core("plugin.vera-mac.feed_list", [:]), r["ok"]?.bool == true else {
            problem = items.isEmpty ? "ядро не ответило — нет связи" : nil
            return
        }
        problem = nil
        items = (r["items"]?.array ?? []).compactMap { o in
            guard let id = o["id"]?.string, let batch = o["batch"]?.string else { return nil }
            return Item(id: id, batch: batch, n: Int(o["n"]?.number ?? 0), total: Int(o["total"]?.number ?? 0),
                        line: o["line"]?.string ?? "", note: o["note"]?.string ?? "", length: o["length"]?.number ?? 0,
                        size: Int(o["size"]?.number ?? 0), choice: o["choice"]?.string ?? "", text: o["text"]?.string ?? "",
                        redo: o["redo"]?.bool ?? false, said: o["said"]?.string ?? "",
                        shots: Int(o["shots"]?.number ?? 1))
        }
        let fm = FileManager.default
        ready = Set(items.map(\.id).filter { fm.fileExists(atPath: local($0).path) })
        // Clips the core no longer lists (two weeks old) go from the phone too.
        let keep = Set(items.map { local($0.id).standardizedFileURL.path })
        Self.sweep(keep: keep)
    }

    nonisolated private static func sweep(keep: Set<String>) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        for case let f as URL in e where f.pathExtension == "mp4" && !keep.contains(f.standardizedFileURL.path) {
            try? fm.removeItem(at: f)
        }
    }

    /// The clip and the next two, fetched in the background, chunk by chunk.
    func prepare(around id: String?) {
        guard let i = items.firstIndex(where: { $0.id == id }) ?? (items.isEmpty ? nil : 0) else { return }
        for item in items[i..<min(items.count, i + 3)] where !ready.contains(item.id) && !fetching.contains(item.id) {
            fetching.insert(item.id)
            Task { await fetch(item); fetching.remove(item.id) }
        }
    }

    private func fetch(_ item: Item) async {
        guard let core else { return }
        let target = local(item.id)
        var data = Data()
        while true {
            guard let r = await core("plugin.vera-mac.feed_get", ["id": .string(item.id), "offset": .number(Double(data.count))]),
                  r["ok"]?.bool == true, let chunk = r["data"]?.string.flatMap({ Data(base64Encoded: $0) }) else {
                progress[item.id] = nil
                return
            }
            data.append(chunk)
            let size = max(1, r["size"]?.number ?? 1)
            progress[item.id] = min(1, Double(data.count) / size)
            if r["last"]?.bool == true || chunk.isEmpty { break }
        }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            ready.insert(item.id)
        } catch {}
        progress[item.id] = nil
    }

    /// The clips' sound with the microphone off: the session is set for plain playback (with the microphone on, the
    /// conversation's session plays them). Without it the session the app was left in may be inactive — no sound.
    static func playbackSession(talkOn: Bool) {
        guard !talkOn else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, options: [])
        try? s.setActive(true)
    }

    /// «сформировать»: the core runs the feed's cron now; until it is done the list is looked at every 30 s.
    private(set) var making: String?
    @ObservationIgnored private var makingTask: Task<Void, Never>?

    func make() async {
        guard let core else { return }
        let r = await core("plugin.vera-mac.feed_make", [:])
        guard r?["ok"]?.bool == true else { problem = r?["error"]?.string ?? "ядро не ответило — нет связи"; return }
        making = r?["text"]?.string ?? "формирую"
        makingTask?.cancel()
        makingTask = Task { [weak self] in
            for _ in 0..<40 {                                   // ~20 минут: пробы приходят по одной
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                await self.refresh()
            }
            self?.making = nil
        }
    }

    /// His mark («like» / «dislike» / «ok», or "" with words only) — shown at once, sent to the core.
    func answer(_ id: String, choice: String, text: String = "") async -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }), let core else { return false }
        let before = items[i]
        if !choice.isEmpty { items[i].choice = choice }
        if !text.isEmpty { items[i].text = items[i].text.isEmpty ? text : items[i].text + " · " + text }
        let r = await core("plugin.vera-mac.feed_answer", ["id": .string(id), "choice": .string(choice), "text": .string(text)])
        if r?["ok"]?.bool != true { items[i] = before; problem = "ответ не дошёл до ядра — повтори"; return false }
        problem = nil
        return true
    }
}

// MARK: Screen

struct FeedScreen: View {
    let feed: Feed
    let talk: Conversation
    let music: Music
    @State private var current: String?
    /// Waiting for his spoken comment on this probe (the next phrase the ears hear).
    @State private var listening: String?
    @State private var startedMic = false
    @State private var typing: String?
    @State private var typed = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if feed.items.isEmpty {
                empty
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(feed.items) { item in
                            page(item).containerRelativeFrame([.horizontal, .vertical]).id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $current)
            }
        }
        .overlay(alignment: .topTrailing) { makeBar }
        .task {
            if music.playing { music.pause() }
            Feed.playbackSession(talkOn: talk.on)
            await feed.refresh()
            if current == nil { current = feed.items.first(where: { $0.choice.isEmpty && $0.text.isEmpty })?.id ?? feed.items.first?.id }
            feed.prepare(around: current)
        }
        .onChange(of: current) { _, id in feed.prepare(around: id); cancelListening() }
        .onChange(of: talk.on) { _, on in Feed.playbackSession(talkOn: on) }
        .onDisappear { cancelListening() }
        .sheet(item: Binding(get: { typing.map { Typing(id: $0) } }, set: { typing = $0?.id })) { t in
            NavigationStack {
                Form { TextField("что не так или что нравится", text: $typed, axis: .vertical).lineLimit(3...8) }
                    .navigationTitle("Своими словами").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Отмена") { typing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Отправить") {
                                let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                                typing = nil; typed = ""
                                if !text.isEmpty { Task { _ = await feed.answer(t.id, choice: "", text: text) } }
                            }
                        }
                    }
            }
            .presentationDetents([.medium])
        }
    }

    private struct Typing: Identifiable { let id: String }

    /// «сформировать» — a new round now: answered probes redone or dropped, the set topped up to ten.
    private var makeBar: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button { Task { await feed.make() } } label: {
                Label("сформировать", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().stroke(Palette.vera.opacity(0.7), lineWidth: 1))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            if let m = feed.making {
                Text(m).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.trailing).frame(maxWidth: 230, alignment: .trailing)
                    .shadow(color: .black.opacity(0.8), radius: 4)
            }
        }
        .padding(.top, 8).padding(.trailing, 14)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 40)).foregroundStyle(Palette.vera)
            Text(feed.loading ? "смотрю, что есть…" : feed.problem ?? "Лента пуста")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            Text("Пробы кадра делает студия Мака ночью или по «сформировать»; приходят по одной.")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.5)).multilineTextAlignment(.center)
            Button("обновить") { Task { await feed.refresh() } }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.vera).padding(.top, 6)
        }
        .padding(32)
    }

    private func page(_ item: Item) -> some View {
        ZStack(alignment: .bottom) {
            if feed.ready.contains(item.id) {
                LoopingClip(url: feed.local(item.id), playing: current == item.id && listening == nil)
            } else {
                VStack(spacing: 10) {
                    ProgressView(value: feed.progress[item.id] ?? 0).tint(Palette.vera).frame(width: 140)
                    Text(feed.progress[item.id] == nil ? "ждёт загрузки" : "загружаю")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("\(item.batch) · \(item.n)/\(item.total)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
                        if item.shots > 1 {
                            Text("сцена · \(item.shots) кадр\(item.shots < 5 ? "а" : "ов")")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                        }
                        if item.redo {
                            Text("переделка").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.vera)
                        }
                        if item.choice == "ok" {
                            Text("готовый кадр").font(.system(size: 11, weight: .bold)).foregroundStyle(.green)
                        }
                    }
                    if item.redo, !item.said.isEmpty {
                        Text("было: «\(item.said)»").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                    }
                    if !item.note.isEmpty {
                        Text(item.note).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    }
                    if listening == item.id {
                        Label("говори — услышу одну фразу", systemImage: "waveform")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.vera)
                    } else if !item.text.isEmpty {
                        Text("ты: «\(item.text)»").font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(3)
                    }
                    if let p = feed.problem { Text(p).font(.system(size: 12)).foregroundStyle(.orange) }
                }
                .shadow(color: .black.opacity(0.8), radius: 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 18) {
                    action("heart.fill", "нравится", on: item.choice == "like", color: Palette.vera) {
                        Task { _ = await feed.answer(item.id, choice: "like") }
                    }
                    action("xmark", "не то", on: item.choice == "dislike", color: .white) {
                        Task { _ = await feed.answer(item.id, choice: "dislike") }
                    }
                    action("checkmark.seal.fill", "ок", on: item.choice == "ok", color: .green) {
                        Task { _ = await feed.answer(item.id, choice: "ok") }
                    }
                    action("mic.fill", "голосом", on: listening == item.id, color: Palette.vera) { listen(item.id) }
                    action("square.and.pencil", "текстом", on: false, color: .white) { typed = ""; typing = item.id }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
    }

    private typealias Item = Feed.Item

    private func action(_ icon: String, _ label: String, on: Bool, color: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(on ? color : .white.opacity(0.9))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(on ? color.opacity(0.25) : .black.opacity(0.35)))
                Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            }
            .shadow(color: .black.opacity(0.6), radius: 4)
        }
        .buttonStyle(.plain)
    }

    /// His comment in his voice: the clip stops, the phone's ears take the next phrase (the microphone is opened for
    /// it if it was off, and closed again after).
    private func listen(_ id: String) {
        if listening == id { cancelListening(); return }
        listening = id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            if !talk.on { startedMic = true; await talk.start() }
            talk.capture = { text in
                Task { @MainActor in
                    listening = nil
                    if startedMic { startedMic = false; talk.stop(); Feed.playbackSession(talkOn: false) }
                    _ = await feed.answer(id, choice: "", text: text)
                }
            }
        }
    }

    private func cancelListening() {
        guard listening != nil else { return }
        talk.capture = nil
        listening = nil
        if startedMic { startedMic = false; talk.stop(); Feed.playbackSession(talkOn: false) }
    }
}

/// One clip, filling the screen, looping while it is the one shown.
struct LoopingClip: UIViewRepresentable {
    let url: URL
    let playing: Bool

    final class View: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var url: URL?
    }

    func makeUIView(context: Context) -> View {
        let v = View()
        v.playerLayer.videoGravity = .resizeAspectFill
        v.playerLayer.player = v.player
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: View, context: Context) {
        if v.url != url {
            v.url = url
            v.player.removeAllItems()
            v.looper = AVPlayerLooper(player: v.player, templateItem: AVPlayerItem(url: url))
        }
        if playing { v.player.play() } else { v.player.pause(); v.player.seek(to: .zero) }
    }

    static func dismantleUIView(_ v: View, coordinator: ()) { v.player.pause() }
}
