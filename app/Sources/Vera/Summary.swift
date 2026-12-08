import AppKit
import CoreGraphics
import Foundation
import HermesBridge
import Observation

/// «Сводка» (docs/cases.md): the reports of the cases pile up in the core; when the owner is at the Mac, Vera offers —
/// «Мария, есть сводка: утро и скаут. Рассказать?» — and says the executors' own short phrases only after his «да»
/// (voice or the board's button); everything in full is on the board in «Дела». Mechanics only, no model: the owner is
/// at the computer — a key or the mouse within a minute, the screen just unlocked or «Привет, Вера»; not at night
/// (23–05); at most one offer in the day and one in the evening (from 18:00), the day turning at 04:00 (`VeraDay`).
/// The offer waits while Vera speaks, hears or a turn runs.
@MainActor @Observable
final class SummaryModel {
    /// Away: no key or mouse this long (the board says «отошёл»).
    static let away: TimeInterval = 15 * 60
    /// At the computer: an input this recent.
    static let present: TimeInterval = 60
    /// How long «Рассказать?» waits for an answer by voice; then the board keeps the button.
    static let answerWindow: TimeInterval = 25

    enum State: Equatable { case idle, asking, telling }
    private(set) var state: State = .idle
    /// Seconds since the last key or mouse (the system's own counter).
    private(set) var idle: TimeInterval = 0
    private(set) var lastOffer: Date?
    /// The last offer's outcome today («потом», «рассказала», «без ответа»…), kept across restarts.
    private(set) var last: (at: Date, outcome: String)? = {
        guard let a = UserDefaults.standard.array(forKey: "vera.summary.last"), a.count == 2,
              let t = a[0] as? Double, let o = a[1] as? String else { return nil }
        return (Date(timeIntervalSince1970: t), o)
    }()
    @ObservationIgnored private var askedAt: Date?
    @ObservationIgnored private var unlocked: Date?
    @ObservationIgnored private var woke: Date?
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var voice: VoiceModel?
    @ObservationIgnored private var offers: SummaryOffers {
        get { (UserDefaults.standard.data(forKey: "vera.summary.offers")).flatMap { try? JSONDecoder().decode(SummaryOffers.self, from: $0) } ?? .init() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "vera.summary.offers") }
    }

    init(voice: VoiceModel) { self.voice = voice }

    private var cases: CasesModel? { voice?.chat.board.cases }

    /// The reports not heard yet — what an offer is about.
    var fresh: [SummaryReport] { SummaryPlan.fresh(cases?.reports ?? [], now: Date()) }

    /// The board's «Дела» shows this summary's state (without starting it: a snapshot stays silent).
    func attach() { cases?.summary = self }

    func start() {
        guard tick == nil else { return }
        attach()
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.unlocked = Date() }
        })
        tick = Task { [weak self] in
            while !Task.isCancelled {
                self?.step()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func note(_ outcome: String, at: Date = Date()) {
        last = (at, outcome)
        UserDefaults.standard.set([at.timeIntervalSince1970, outcome], forKey: "vera.summary.last")
    }

    /// The owner is at the Mac now (an input within a minute, the screen just unlocked, «Привет, Вера»).
    private var here: Bool {
        let now = Date()
        return idle < Self.present || [unlocked, woke].contains { $0.map { now.timeIntervalSince($0) < Self.present } ?? false }
    }

    /// Why the summary speaks or keeps quiet now — the board's line.
    var statusLine: String {
        guard let voice else { return "" }
        let busy = voice.speaking || voice.hearing || voice.chat.transcript.running || !voice.chat.transcript.pending.isEmpty
        return SummaryStatus.line(.init(now: Date(), fresh: fresh.count, offers: offers, here: here, idle: idle, busy: busy,
                                        asking: state == .asking, telling: state == .telling, last: last,
                                        micOn: voice.listening), away: Self.away)
    }

    /// «Привет, Вера» — the owner is here.
    func noteWake() { woke = Date() }

    private func step() {
        idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let now = Date()
        if state == .asking, let t = askedAt, now.timeIntervalSince(t) > Self.answerWindow { state = .idle; note("без ответа", at: t) }
        guard state == .idle, let voice else { return }
        // Only where an answer can come: with the microphone closed Vera keeps quiet — the summary waits on the board.
        guard voice.listening, here, offers.canOffer(at: now), !fresh.isEmpty else { return }
        // Not over Vera's own talk: speaking, hearing, a turn running or a question of the agent open.
        guard !voice.speaking, !voice.hearing, !voice.chat.transcript.running, voice.chat.transcript.pending.isEmpty else { return }
        offer(now)
    }

    private func offer(_ now: Date) {
        guard let voice else { return }
        var o = offers; o.mark(at: now); offers = o
        lastOffer = now
        state = .asking
        askedAt = now
        note("спросила", at: now)
        voice.say(SummaryPlan.offer(fresh, owner: LocalSettings.load(dataRoot: voice.chat.board.runtime.dataRoot).owner))
    }

    /// A phrase heard while Vera is inactive: taken only if it is «да» / «потом» to an open «Рассказать?» — Vera does
    /// not become active, other phrases are not hers (and do not drop the offer).
    func answerHeard(_ said: String) -> Bool {
        guard state == .asking, SummaryAnswer.parse(said) != nil else { return false }
        return answer(said)
    }

    /// A phrase while «Рассказать?» is open: true — it was the answer (else it goes on to the agent, and the offer is
    /// dropped: the owner is busy with something else).
    func answer(_ said: String) -> Bool {
        guard state == .asking else { return false }
        switch SummaryAnswer.parse(said) {
        case .yes: tell(); return true
        case .later: state = .idle; note("потом", at: askedAt ?? Date()); voice?.say("Хорошо, потом."); return true
        case nil: state = .idle; note("занят другим", at: askedAt ?? Date()); return false
        }
    }

    /// The owner's «да» (voice or the board's button): the short phrases aloud, marked heard once said to the end — cut
    /// (barge-in, «замолчать»), they stay new and are offered again.
    func tell() {
        guard let voice, let cases else { return }
        let list = fresh
        guard !list.isEmpty else { state = .idle; return }
        note(state == .asking ? "рассказала" : "рассказала по кнопке", at: state == .asking ? (askedAt ?? Date()) : Date())
        state = .telling
        let told = SummaryPlan.tell(list, asks: cases.inbox.count)
        told.lines.forEach { voice.say($0) }
        Task {
            if await voice.spokeThrough() {
                for r in told.said { await cases.heard(r.caseId, report: r.id, how: "voice") }
            } else {
                note("прервали — осталась новой")
            }
            state = .idle
        }
    }

    /// «Вера, дай сводку»: the new reports (as «да»), or, when all are heard, the day's again — the voice may have been
    /// off or cut when they were told. Nothing new is marked heard by a repeat.
    func onDemand() {
        guard let voice, let cases else { return }
        if !fresh.isEmpty { tell(); return }
        state = .idle
        let recent = SummaryPlan.recent(cases.reports, now: Date())
        guard !recent.isEmpty else { voice.say("Отчётов за сутки нет."); return }
        note("повторила по просьбе")
        SummaryPlan.tell(recent, asks: cases.inbox.count).lines.forEach { voice.say($0) }
    }

    /// «прочитал» on the board: the report counts as heard without the voice.
    func read(_ caseId: String, report: String) {
        Task { await cases?.heard(caseId, report: report, how: "board") }
    }
}
