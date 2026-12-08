import AppKit
import HermesBridge
import Observation
import SwiftUI
import VeraKit

/// «Дела» — the owner's inbox (docs/cases.md): what waits for him and how to answer, then each case in its own view.
/// A case is the work of an executor — a Hermes cron (the scout), Claude for Vera's development — kept in the core as
/// `cases/<id>/state.json`; the owner's presses go back through the plugin vera-cases (`answer`), the executor reads
/// them. Vera only shows and passes on: what an answer means is the executor's business.
@MainActor @Observable
final class CasesModel {
    struct Number: Hashable { let label: String; let value: String }
    struct Item: Hashable { let mark: String?; let text: String; let note: String? }
    struct Ask: Hashable {
        let id: String
        let text: String
        /// Why the executor brings it to the owner — in plain words.
        let why: String?
        let detail: String?
        let url: URL?
        let choices: [String]
        /// What happens after each answer, as the executor promises it.
        let next: [String: String]
        /// The executor takes the owner's own words here too: the field's hint («что поправить»); nil — buttons only.
        var reply: String? = nil
    }
    /// An answer the owner gave and what the executor made of it (nil — it has not read it yet).
    struct Answer: Hashable { let ask: String; let choice: String; let text: String?; let at: Date?; let result: String?; var reply: String? = nil }
    /// The executor's latest result: a phrase for the voice, the whole of it for the board, heard or not.
    struct Report: Hashable { let id: String; let at: Date?; let say: String; let text: String?; let important: Bool; let heard: Bool }
    struct Case: Identifiable, Hashable {
        let id: String
        let title: String
        let executor: String?
        let status: String?
        let updated: Date?
        let color: String?
        let view: String?
        let numbers: [Number]
        let items: [Item]
        let asks: [Ask]
        let answers: [Answer]
        let report: Report?
        /// The owner's meetings this case knows of (the morning brief writes them).
        var today: [Meeting] = []
    }

    private(set) var cases: [Case] = []
    private(set) var loaded = false
    /// Answers on their way to the core: case/ask → the choice.
    private(set) var sending: [String: String] = [:]
    private(set) var problem: String?
    @ObservationIgnored private weak var board: BoardModel?
    /// The summary (voice side) — set when it starts; the board's «рассказать» goes through it.
    @ObservationIgnored weak var summary: SummaryModel?
    @ObservationIgnored private var poll: Task<Void, Never>?

    init(board: BoardModel) { self.board = board }

    func start() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // Until the first answer (the line to the core is still coming up) — soon again.
                try? await Task.sleep(for: .seconds(self?.loaded == true ? 20 : 2))
            }
        }
    }

    func refresh() async {
        guard let board, let r = try? await board.quietCall("plugin.vera-cases.list", [:], timeout: .seconds(10)),
              r["ok"]?.bool == true else { return }
        let list = (r["cases"]?.array ?? []).compactMap(Self.parse)
        loaded = true
        if list != cases { cases = list }
    }

    /// A button, or — `reply` — the owner's own words where the executor asked for them.
    func answer(_ c: Case, _ a: Ask, _ choice: String, reply: String? = nil) {
        let key = "\(c.id)/\(a.id)"
        guard sending[key] == nil, let board else { return }
        sending[key] = choice
        problem = nil
        var params: [String: JSONValue] = ["case": .string(c.id), "ask": .string(a.id), "choice": .string(choice)]
        if let reply { params["reply"] = .string(reply) }
        Task {
            // The real reason on the header (a timeout, no line, the core's refusal) — not one word for all of them.
            do {
                let r = try await board.quietCall("plugin.vera-cases.answer", params, timeout: .seconds(10))
                if r["ok"]?.bool != true { problem = "«\(choice)» не принято: \(r["error"]?.string ?? "ядро не сказало почему")" }
            } catch {
                problem = "«\(choice)» не дошло до ядра: \(error)"
            }
            await refresh()
            sending[key] = nil
        }
    }

    /// `--snapshot-flows` only: one case with a report, to see the summary drawn. Never in a normal run.
    func drawingSample() {
        let now = Date()
        cases.removeAll { $0.id == "sample" }
        cases.insert(Case(id: "sample", title: "Утро", executor: "крон Hermes · 8:00", status: "ok", updated: now, color: "hermes",
                          view: nil, numbers: [], items: [], asks: [], answers: [],
                          report: Report(id: "1", at: now.addingTimeInterval(-3600), say: "Встреч нет, срочных писем нет.",
                                         text: "📅 Календарь: встреч нет.\n📬 Почта: нового нет.\n⏰ Сегодня в 12:00 — разовое напоминание.",
                                         important: false, heard: false),
                          today: [Meeting(start: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(-2.5 * 3600), title: "Утренний созвон",
                                          place: nil, url: nil),
                                  Meeting(start: now.addingTimeInterval(20 * 60), end: now.addingTimeInterval(50 * 60), title: "Интро-созвон с компанией",
                                          place: "Google Meet", url: URL(string: "https://meet.google.com/"))]), at: 0)
        loaded = true
    }

    /// The owner heard a report (by voice, after his «да») or marked it read on the board.
    func heard(_ caseId: String, report: String, how: String) async {
        guard let board else { return }
        _ = try? await board.quietCall("plugin.vera-cases.heard",
                                       ["case": .string(caseId), "report": .string(report), "how": .string(how)], timeout: .seconds(10))
        await refresh()
    }

    /// Every report as the summary sees it.
    var reports: [SummaryReport] {
        cases.compactMap { c in c.report.map { SummaryReport(caseId: c.id, caseTitle: c.title, id: $0.id, at: $0.at, say: $0.say,
                                                              important: $0.important, heard: $0.heard) } }
    }

    /// Every open ask of every case, the newest case first — the inbox.
    var inbox: [(Case, Ask)] { cases.flatMap { c in c.asks.map { (c, $0) } } }

    static func parse(_ v: JSONValue) -> Case? {
        guard let id = v["id"]?.string else { return nil }
        func text(_ j: JSONValue?) -> String? {
            if let s = j?.string { return s }
            if let n = j?.number { return n.rounded() == n ? Int(n).formatted(.number.locale(Theme.locale)) : String(format: "%.1f", n) }
            return nil
        }
        return Case(
            id: id, title: v["title"]?.string ?? id, executor: v["executor"]?.string, status: v["status"]?.string,
            updated: v["updated"]?.number.map(Date.init(timeIntervalSince1970:)), color: v["color"]?.string, view: v["view"]?.string,
            numbers: (v["numbers"]?.array ?? []).compactMap { n in n["label"]?.string.map { Number(label: $0, value: text(n["value"]) ?? "—") } },
            items: (v["items"]?.array ?? []).compactMap { i in i["text"]?.string.map { Item(mark: text(i["mark"]), text: $0, note: text(i["note"])) } },
            asks: (v["asks"]?.array ?? []).compactMap { a in
                guard let aid = a["id"]?.string, let t = a["text"]?.string else { return nil }
                var next: [String: String] = [:]
                for (k, n) in a["next"]?.object ?? [:] { if let s = n.string { next[k] = s } }
                return Ask(id: aid, text: t, why: a["why"]?.string, detail: a["detail"]?.string, url: a["url"]?.string.flatMap(URL.init(string:)),
                           choices: (a["choices"]?.array ?? []).compactMap(\.string), next: next, reply: a["reply"]?.string)
            },
            answers: (v["answers"]?.array ?? []).compactMap { a in
                guard let ask = a["ask"]?.string else { return nil }
                return Answer(ask: ask, choice: a["choice"]?.string ?? "", text: a["text"]?.string,
                              at: a["t"]?.number.map(Date.init(timeIntervalSince1970:)), result: a["result"]?.string,
                              reply: a["reply"]?.string)
            },
            report: v["report"].flatMap { r in
                guard let rid = r["id"]?.string, let say = r["say"]?.string else { return nil }
                return Report(id: rid, at: r["t"]?.number.map(Date.init(timeIntervalSince1970:)), say: say, text: r["text"]?.string,
                              important: r["important"]?.bool == true, heard: r["heard"]?.bool == true)
            },
            today: (v["today"]?.array ?? []).compactMap { e in
                guard let start = e["start"]?.number, let title = e["title"]?.string else { return nil }
                return Meeting(start: Date(timeIntervalSince1970: start), end: e["end"]?.number.map(Date.init(timeIntervalSince1970:)),
                               title: title, place: e["where"]?.string, url: e["url"]?.string.flatMap(URL.init(string:)))
            })
    }

    /// Today's meetings of all cases, in time order — while one is still ahead or going on; when all are over the
    /// block goes away (a past meeting must not hold the first place in «Дела»).
    func meetings(_ now: Date) -> [Meeting] {
        let all = Meeting.today(cases.flatMap(\.today), now: now)
        return all.contains { $0.phase(now) != .over } ? all : []
    }

    /// A case's colour by the name its executor gives (the board's domains).
    static func color(_ name: String?) -> Color {
        switch name {
        case "ok", "green": Theme.ok
        case "hermes": Theme.hermes
        case "session", "violet": Theme.session
        case "human": Theme.human
        case "llm", "yellow": Theme.llm
        case "tool": Theme.tool
        default: Theme.vera
        }
    }
}

/// «Дела» inside the MacBook (the cases live in the core, the owner answers here): the summary — its state, the new
/// reports' phrases, «рассказать» — then the open questions as cards with their buttons, newest first; the rest and
/// every case's own view behind «все ▸». Not clickable as a tile: only the buttons are.
struct MacCasesRow: View {
    let cases: CasesModel
    static let height: CGFloat = 214
    static let summaryW: CGFloat = 330
    static let askW: CGFloat = 372

    var body: some View {
        let inbox = cases.inbox
        let fresh = SummaryPlan.fresh(cases.reports, now: Date())
        let meetingsW = cases.meetings(Date()).isEmpty ? 0 : TodayMeetings.width + 10
        let room = max(1, Int((EarsTile<EmptyView, EmptyView, EmptyView>.inner - Self.summaryW - meetingsW - 40) / (Self.askW + 10)))
        VStack(alignment: .leading, spacing: 0) {
            // A window, as «Разговор»: its bar (the panel's too), «развернуть / свернуть» at the right.
            WindowBar(icon: OverlayLayer.Kind.cases.icon, title: "Дела", tint: Theme.vera) {
                Text(!cases.loaded ? "читаю у ядра…" : inbox.isEmpty ? "ничего не ждёт тебя" : "ждут тебя \(inbox.count)")
                    .font(.mono(8.5, .semibold)).foregroundStyle(inbox.isEmpty ? .white.opacity(0.5) : Theme.vera)
                Spacer()
                if let p = cases.problem { Text(p).font(.mono(8)).foregroundStyle(Theme.warn).lineLimit(1) }
                // Everything else — the whole inbox, the answers, each case — in the projection over the board.
                if inbox.count > room { Text("ещё \(inbox.count - room)").font(.mono(8.5, .semibold)).foregroundStyle(Theme.vera.opacity(0.8)) }
                WindowToggle(kind: .cases)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))
            HStack(alignment: .top, spacing: 10) {
                if !cases.meetings(Date()).isEmpty {
                    TodayMeetings(cases: cases).frame(width: TodayMeetings.width, height: Self.height - 52, alignment: .topLeading)
                }
                summary(fresh).frame(width: Self.summaryW, height: Self.height - 52, alignment: .topLeading)
                ForEach(Array(inbox.prefix(room).enumerated()), id: \.offset) { _, pair in
                    AskCard(cases: cases, c: pair.0, a: pair.1).frame(width: Self.askW, height: Self.height - 52, alignment: .topLeading)
                }
                if inbox.isEmpty {
                    Text("вопросов нет — когда исполнитель (Скаут, Развитие Веры…) спросит, карточка с кнопками появится здесь")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35)).frame(maxWidth: 360, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.vera.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.vera.opacity(0.7), lineWidth: 1))
    }

    /// The summary: why it speaks or keeps quiet, the new reports' phrases, «рассказать».
    private func summary(_ fresh: [SummaryReport]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("СВОДКА").font(.mono(8, .bold)).tracking(1.2).foregroundStyle(Theme.vera)
                Text(fresh.isEmpty ? "" : "новых \(fresh.count)").font(.mono(8)).foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 4)
                if !fresh.isEmpty, let summary = cases.summary {
                    Button { summary.tell() } label: {
                        Text(summary.state == .telling ? "говорю…" : "рассказать").font(.mono(8, .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.vera, in: Capsule())
                    }
                    .buttonStyle(.plain).disabled(summary.state == .telling)
                }
            }
            if let line = cases.summary?.statusLine {
                Text(line).font(.mono(7.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
            }
            ForEach(fresh.prefix(4), id: \.caseId) { r in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(r.caseTitle.lowercased()).font(.mono(7.5, .semibold)).foregroundStyle(r.important ? Theme.warn : Theme.vera)
                        .frame(width: 96, alignment: .leading).lineLimit(1)
                    Text(r.say).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.vera.opacity(0.3), lineWidth: 1))
    }
}

/// «Дела» in the projection (the layer over the board, «⤢» on the strip): the whole inbox on the left (what waits for the owner, with the answers offered), the cases to the
/// right, each in its own view (its numbers as a funnel or as steps, its short list).
struct CasesPanel: View {
    let cases: CasesModel

    var done: (() -> Void)? = nil
    /// Off in a snapshot (ImageRenderer does not draw a ScrollView).
    var scrollable = true
    static let width: CGFloat = 1180
    static let height: CGFloat = 680
    static let inboxW: CGFloat = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Theme.vera).frame(width: 8, height: 8)
                Text("Дела").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                Text("vera-cases · что ждёт тебя, дальше каждое дело в своём виде").font(.mono(8)).foregroundStyle(Theme.vera.opacity(0.65))
                Spacer()
                if let done { Button("Закрыть", action: done).keyboardShortcut(.cancelAction) }
                Text(Theme.Origin.ours.text).font(.mono(7.5, .bold)).tracking(0.8).foregroundStyle(Theme.Origin.ours.color)
                    .padding(.horizontal, 6).padding(.vertical, 2).overlay(Capsule().stroke(Theme.Origin.ours.color.opacity(0.5), lineWidth: 0.8))
            }
            // Both columns scroll within the panel, whatever its size (it is resized by its corner): more cases or a
            // long post must not fall off the bottom.
            HStack(alignment: .top, spacing: 12) {
                inbox.frame(minWidth: 340, idealWidth: Self.inboxW, maxWidth: Self.inboxW)
                MaybeScroll(scrollable: scrollable) {
                    VStack(spacing: 12) {
                        ForEach(cases.cases) { c in CaseCard(c: c).frame(maxWidth: .infinity) }
                        if cases.cases.isEmpty { Text("дел пока нет").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }

    private var inbox: some View {
        let list = cases.inbox
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("ВХОДЯЩИЙ").font(.mono(8, .bold)).tracking(1.2).foregroundStyle(Theme.human)
                Text(list.isEmpty ? "ничего не ждёт тебя" : "ждут тебя \(list.count) · наведи на кнопку — увидишь, что будет дальше")
                    .font(.mono(8)).foregroundStyle(.white.opacity(0.5))
                Spacer()
                if let p = cases.problem { Text(p).font(.mono(8)).foregroundStyle(Theme.warn).lineLimit(1) }
            }
            if !cases.loaded {
                Text("дела ещё не прочитаны у ядра").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
            }
            if !cases.meetings(Date()).isEmpty { TodayMeetings(cases: cases, wide: true) }
            MaybeScroll(scrollable: scrollable) {
                VStack(alignment: .leading, spacing: 8) {
                    reports
                    ForEach(Array(list.enumerated()), id: \.offset) { _, pair in AskCard(cases: cases, c: pair.0, a: pair.1) }
                }
            }
            answers
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.human.opacity(0.4), lineWidth: 1))
    }

    /// «Сводка»: each case's latest report in full — the new ones first; the voice says only their first phrases.
    @ViewBuilder private var reports: some View {
        let now = Date()
        let all = cases.cases.compactMap { c in c.report.map { (c, $0) } }
            .filter { $0.1.at.map { now.timeIntervalSince($0) < SummaryPlan.maxAge } ?? true }
            .sorted { a, b in a.1.heard != b.1.heard ? !a.1.heard : (a.1.at ?? .distantPast) > (b.1.at ?? .distantPast) }
        if !all.isEmpty {
            HStack(spacing: 8) {
                Text("СВОДКА").font(.mono(8, .bold)).tracking(1.2).foregroundStyle(Theme.vera)
                Text(cases.summary.map { $0.statusLine } ?? "вслух — по фразе, когда ты у Мака и скажешь «да»; ночью 23–05 — молчу")
                    .font(.mono(7.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Spacer()
                if all.contains(where: { !$0.1.heard }), let summary = cases.summary {
                    Button { summary.tell() } label: {
                        Text("рассказать").font(.mono(8, .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.vera, in: Capsule())
                    }
                    .buttonStyle(.plain).disabled(summary.state == .telling)
                }
            }
            ForEach(all, id: \.0.id) { c, r in
                ReportCard(c: c, r: r, read: { cases.summary?.read(c.id, report: r.id) }, whole: !Self.repeats(r, c.asks))
            }
        }
    }

    /// A report whose whole text is already an open question of its case (an idea offered for «делаем / позже / нет»):
    /// the card below says it, with its buttons — the report keeps only its phrase.
    static func repeats(_ r: CasesModel.Report, _ asks: [CasesModel.Ask]) -> Bool {
        guard let t = r.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        return asks.contains { a in [a.text, a.why ?? ""].contains { !$0.isEmpty && (t.contains($0) || $0.contains(t)) } }
    }

    /// What the owner answered lately and what each executor made of it — so a press is never lost from sight.
    private var answers: some View {
        let all = cases.cases.flatMap { c in c.answers.map { (c, $0) } }.sorted { ($0.1.at ?? .distantPast) > ($1.1.at ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 4) {
            Text("ТВОИ ОТВЕТЫ").font(.mono(8, .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.5))
            if all.isEmpty { Text("пока ни одного").font(.mono(8)).foregroundStyle(.white.opacity(0.35)) }
            ForEach(Array(all.prefix(5).enumerated()), id: \.offset) { _, pair in
                let (c, a) = pair
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("✓ \(a.choice)").font(.mono(8.5, .semibold)).foregroundStyle(CasesModel.color(c.color)).frame(width: 90, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.text ?? a.ask).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        if let r = a.reply { Text("«\(r)»").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(2) }
                        Text(a.result.map { "\(c.title): \($0)" } ?? "\(c.title) ещё не прочитал — \(c.executor ?? "исполнитель") заберёт сам")
                            .font(.mono(7.5)).foregroundStyle(a.result == nil ? Theme.warn.opacity(0.8) : Theme.ok.opacity(0.85)).lineLimit(1)
                    }
                }
            }
        }
        .padding(.top, 6)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }
}

/// One case's report: the phrase for the voice, then all of it.
struct ReportCard: View {
    let c: CasesModel.Case
    let r: CasesModel.Report
    let read: () -> Void
    /// The whole text under the phrase (off when an open question of the case already says it).
    var whole = true

    var body: some View {
        let color = CasesModel.color(c.color)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(c.title.lowercased()).font(.mono(8, .semibold)).foregroundStyle(color)
                if r.important { Text("важное").font(.mono(7.5, .bold)).foregroundStyle(Theme.warn) }
                if let t = r.at { Text(Format.ago(t.timeIntervalSince1970, now: Date())).font(.mono(7.5)).foregroundStyle(.white.opacity(0.4)) }
                Spacer(minLength: 4)
                if r.heard {
                    Text("✓ услышал").font(.mono(7.5)).foregroundStyle(Theme.ok.opacity(0.8))
                } else {
                    Button(action: read) { Text("прочитал").font(.mono(8, .semibold)).foregroundStyle(.white.opacity(0.7)) }
                        .buttonStyle(.plain).help("Отметить прочитанным: вслух его не предложу")
                }
            }
            Text("🗣 " + r.say).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(r.heard ? 0.6 : 0.92))
            if whole, let t = r.text { Text(t).font(.system(size: 11.5)).foregroundStyle(.white.opacity(r.heard ? 0.5 : 0.75)).textSelection(.enabled) }
        }
        .padding(9)
        .background(.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(color.opacity(r.heard ? 0.15 : 0.45), lineWidth: 1))
    }
}

/// One question for the owner, readable on its own: what it is, why it is here, a link to look, the answers — and,
/// under the pointer, what each answer will lead to.
struct AskCard: View {
    let cases: CasesModel
    let c: CasesModel.Case
    let a: CasesModel.Ask
    @State private var hovered: String?
    /// A long `why` (a post to approve) is read whole before the button: three lines, or all on «читать целиком».
    @State private var whole = false
    /// The owner's own answer, where the executor takes one (`reply`).
    @State private var own = ""
    /// «копировать» was pressed: the text is in the clipboard (a reply he pastes into a form himself).
    @State private var copied = false

    var body: some View {
        let color = CasesModel.color(c.color)
        let sent = cases.sending["\(c.id)/\(a.id)"]
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(c.title.lowercased()).font(.mono(8, .semibold)).foregroundStyle(color)
                Spacer(minLength: 4)
                if let url = a.url {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Text("открыть ↗").font(.mono(8, .semibold)).foregroundStyle(Theme.session)
                    }
                    .buttonStyle(.plain).help(url.absoluteString)
                }
            }
            Text(a.text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
            if let w = a.why {
                Text(w).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.72)).lineLimit(whole ? nil : 3)
                    .fixedSize(horizontal: false, vertical: whole).textSelection(.enabled)
                if w.count > 220 {
                    HStack(spacing: 12) {
                        Button { whole.toggle() } label: {
                            Text(whole ? "свернуть" : "читать целиком").font(.mono(8, .semibold)).foregroundStyle(color)
                        }.buttonStyle(.plain)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(w, forType: .string)
                            copied = true
                        } label: {
                            Text(copied ? "скопировано ✓" : "копировать").font(.mono(8, .semibold)).foregroundStyle(color)
                        }.buttonStyle(.plain).help("текст целиком — в буфер обмена")
                    }
                }
            }
            if let d = a.detail { Text(d).font(.mono(7.5)).foregroundStyle(.white.opacity(0.42)).lineLimit(2) }
            HStack(spacing: 6) {
                ForEach(Array(a.choices.enumerated()), id: \.offset) { i, choice in
                    Button { cases.answer(c, a, choice) } label: {
                        Text(sent == choice ? "\(choice)…" : choice).font(.mono(8.5, .semibold))
                            .foregroundStyle(i == 0 ? .black : .white.opacity(0.7))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(i == 0 ? color : .clear, in: Capsule())
                            .overlay(Capsule().stroke(i == 0 ? color : .white.opacity(0.3), lineWidth: 1))
                    }
                    .buttonStyle(.plain).disabled(sent != nil)
                    .onHover { hovered = $0 ? choice : (hovered == choice ? nil : hovered) }
                    .help(a.next[choice] ?? "")
                }
                Spacer(minLength: 4)
            }
            if let hint = a.reply {
                HStack(spacing: 6) {
                    TextField(hint, text: $own, axis: .vertical).textFieldStyle(.plain).font(.system(size: 11.5))
                        .lineLimit(1...4).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(color.opacity(0.35), lineWidth: 1))
                        .onSubmit(sendOwn)
                    Button(action: sendOwn) {
                        Text(sent == "свой ответ" ? "ответить…" : "ответить").font(.mono(8.5, .semibold)).foregroundStyle(color)
                            .padding(.horizontal, 9).padding(.vertical, 4).overlay(Capsule().stroke(color, lineWidth: 1))
                    }
                    .buttonStyle(.plain).disabled(sent != nil || own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Text(hovered.map { h in a.next[h].map { "\(h) → \($0)" } ?? "\(h) → \(c.title) решит сам" }
                 ?? (a.next.isEmpty ? " " : "наведи на кнопку — что будет дальше"))
                .font(.mono(7.5)).foregroundStyle(hovered == nil ? .white.opacity(0.3) : color.opacity(0.9)).lineLimit(2)
        }
        .padding(9)
        .background(.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(color.opacity(0.3), lineWidth: 1))
    }

    private func sendOwn() {
        let text = own.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        cases.answer(c, a, "свой ответ", reply: text)
    }
}

/// One case in its own view: header, the numbers (a funnel of bars, or steps), the short list.
struct CaseCard: View {
    let c: CasesModel.Case
    static let shortStatus = 28

    var body: some View {
        let color = CasesModel.color(c.color)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 7, height: 7)
                // The title is never cut: the executor's note gives way first.
                Text(c.title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1).fixedSize()
                if let e = c.executor { Text(e).font(.mono(8)).foregroundStyle(.white.opacity(0.45)).lineLimit(1) }
                Spacer(minLength: 4)
                if let s = c.status, s.count <= Self.shortStatus { Text(s).font(.mono(8, .semibold)).foregroundStyle(color).lineLimit(1).fixedSize() }
            }
            // A long status is a sentence: its own line, read whole, not cut at the header's edge.
            if let s = c.status, s.count > Self.shortStatus {
                Text(s).font(.mono(8, .semibold)).foregroundStyle(color).lineLimit(2)
            }
            if !c.numbers.isEmpty { c.view == "steps" ? AnyView(steps(color)) : AnyView(bars(color)) }
            if let r = c.report {
                Text("🗣 " + r.say).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(r.heard ? 0.5 : 0.85)).lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(c.items.prefix(c.view == "steps" ? 3 : 2).enumerated()), id: \.offset) { _, i in
                    HStack(spacing: 8) {
                        if let m = i.mark { Text(m).font(.mono(8, .semibold)).foregroundStyle(color).frame(width: 52, alignment: .leading).lineLimit(1) }
                        Text(i.text).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        Spacer(minLength: 4)
                        if let n = i.note { Text(n).font(.mono(8)).foregroundStyle(.white.opacity(0.45)).lineLimit(1) }
                    }
                    .padding(.vertical, 3.5)
                    .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
                }
            }
            Spacer(minLength: 0)
            if let u = c.updated {
                Text("обновлено \(Format.ago(u.timeIntervalSince1970, now: Date()))").font(.mono(7.5)).foregroundStyle(.white.opacity(0.35))
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.45), lineWidth: 1))
    }

    /// A funnel: bars by value (log scale — a thousand collected and two answered both stay visible), labels under.
    private func bars(_ color: Color) -> some View {
        let values = c.numbers.map { Double($0.value.filter(\.isNumber)) ?? 0 }
        let top = log10(max(values.max() ?? 1, 1) + 1)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(c.numbers.enumerated()), id: \.offset) { k, n in
                VStack(spacing: 2) {
                    Text(n.value).font(.mono(8.5, .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.25 + 0.6 * Double(k) / Double(max(1, c.numbers.count - 1))))
                        .frame(height: max(3, 34 * log10(values[k] + 1) / max(top, 0.01)))
                    Text(n.label).font(.mono(7)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 62, alignment: .bottom)
    }

    private func steps(_ color: Color) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(c.numbers.enumerated()), id: \.offset) { _, n in
                VStack(spacing: 1) {
                    Text(n.value).font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(n.value == "0" ? .white.opacity(0.4) : color)
                    Text(n.label).font(.mono(7.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
}

/// «Сегодня» — the owner's meetings of the day, the brightest thing in «Дела»: big time, what and where, a countdown that
/// keeps itself current. Amber while ahead, pink when it is half an hour away or going on, faint when over.
struct TodayMeetings: View {
    let cases: CasesModel
    var wide = false
    static let width: CGFloat = 270

    var body: some View {
        TimelineView(.every(20)) { ctx in
            let all = cases.meetings(ctx.date)
            let ahead = all.filter { $0.phase(ctx.date) != .over }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("СЕГОДНЯ").font(.mono(8, .bold)).tracking(1.2).foregroundStyle(Theme.warn)
                    Text("впереди \(ahead.count)").font(.mono(8)).foregroundStyle(.white.opacity(0.55))
                    Spacer(minLength: 0)
                }
                if wide {
                    HStack(alignment: .top, spacing: 8) { ForEach(all, id: \.self) { row($0, ctx.date) } }
                } else {
                    ForEach(all, id: \.self) { row($0, ctx.date) }
                    Spacer(minLength: 0)
                }
            }
            .padding(9)
            .background(Theme.warn.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.warn.opacity(ahead.isEmpty ? 0.25 : 0.8), lineWidth: 1.2))
            .shadow(color: Theme.warn.opacity(ahead.isEmpty ? 0 : 0.35), radius: 8)
        }
    }

    private func row(_ m: Meeting, _ now: Date) -> some View {
        let p = m.phase(now)
        let over = p == .over
        let hot: Bool = { if case .soon = p { return true }; if case .now = p { return true }; return false }()
        let tint = over ? Color.white.opacity(0.35) : hot ? Theme.vera : Theme.warn
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Self.clock(m.start) + (m.end.map { "–" + Self.clock($0) } ?? ""))
                    .font(.system(size: over ? 13 : 19, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(tint)
                Text(Meeting.countdown(p)).font(.mono(8.5, .semibold)).foregroundStyle(tint.opacity(over ? 1 : 0.9))
            }
            Text(m.title).font(.system(size: over ? 11 : 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(over ? 0.4 : 0.95)).lineLimit(2)
            if !over, m.place != nil || m.url != nil {
                HStack(spacing: 6) {
                    if let place = m.place { Text(place).font(.mono(8)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
                    if let url = m.url {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Text("открыть").font(.mono(8, .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(tint, in: Capsule())
                        }
                        .buttonStyle(.plain).help(url.absoluteString)
                    }
                }
            }
        }
        .padding(.vertical, 3).padding(.horizontal, hot ? 6 : 0)
        .background(hot ? Theme.vera.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: wide ? 260 : .infinity, alignment: .leading)
    }

    static func clock(_ d: Date) -> String { d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
}
