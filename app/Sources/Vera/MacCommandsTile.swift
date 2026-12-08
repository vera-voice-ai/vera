import SwiftUI
import HermesBridge
import VeraKit
import VeraListen
import PhoneWire

/// What the Mac understands by voice — mechanics without Hermes: the key phrase and the answers to Vera's own
/// questions (a permission, «Рассказать?»); then the Mac's hands the core calls (plugin vera-mac) and the keys. Every
/// phrase and action comes from the code's own tables (`WakePhrase`, `VoiceApproval`, `SummaryAnswer`, `MacTool`), so
/// the board cannot differ from what works. Counts — this run's (voice) and today's (hands, from the pulse).
struct MacCommandsTile: View {
    let voice: VoiceModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(Theme.vera).frame(width: 8, height: 8)
                Text("Команды MacBook").font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                Text("macbook/voice").font(.mono(8)).foregroundStyle(.white.opacity(0.45))
                Spacer()
            }
            section("ГОЛОСОМ · НА МАКЕ БЕЗ HERMES", Theme.vera)
            row("«\(WakePhrase.shown)»", "Вера активна; \(Int(VoiceModel.wakeIdle)) с тишины — снова ждёт", voice.map { $0.wakes })
            row("«\(WakePhrase.shown), …» с просьбой", "просьба сразу уходит агенту", nil)
            row("заговори поверх Веры", "громче порога у микрофона — перебьёшь (её голос вычитается); ещё ⌘L или «замолчать»", nil)
            row("«Вера, " + SummaryRequest.phrases.prefix(2).joined(separator: " / ") + "»",
                "сводка: новые отчёты, а если всё услышано — сутки ещё раз", voice.map { $0.summaryAsks })
                .help(SummaryRequest.phrases.map { "Вера, \($0)" }.joined(separator: " / "))
            Text("сказанное без «\(WakePhrase.shown)» пишется в журнал фона, агенту не уходит").font(.mono(7)).foregroundStyle(.white.opacity(0.35))
            section("МУЗЫКА · «ВЕРА, …» — СРАЗУ, БЕЗ HERMES, ОТВЕТ — ЗВУК", Theme.session)
            ForEach(QuickCommand.shown.filter(\.isMusic), id: \.self) { c in
                row("«Вера, " + (QuickCommand.table[c] ?? []).prefix(2).joined(separator: " / ") + "»", c.title,
                    voice.map { $0.quickCounts[c] ?? 0 })
                    .help((QuickCommand.table[c] ?? []).joined(separator: " / "))
            }
            Text("плеер Веры молчит — «пауза / дальше / назад» жмут медиа-клавиши Мака (YouTube, Spotify…), «громче / тише» — звук Мака")
                .font(.mono(7)).foregroundStyle(.white.opacity(0.35)).fixedSize(horizontal: false, vertical: true)
            section("МАК · «ВЕРА, …» — СРАЗУ, БЕЗ HERMES", Theme.config)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], alignment: .leading, spacing: 3) {
                ForEach(MacAction.shown, id: \.self) { a in
                    row("«" + (MacAction.table[a] ?? []).prefix(2).joined(separator: " / ") + "»", a.title,
                        voice.map { $0.macCounts[a] ?? 0 })
                        .help((MacAction.table[a] ?? []).joined(separator: " / "))
                }
            }
            row("«Вера, открой / запусти <приложение>»", "открыть приложение по названию: «телеграм», «сафари»…",
                voice.map { $0.macCounts[.open] ?? 0 })
            Text("яркость и подсветка — через закрытые функции macOS, могут перестать работать с обновлением; «не беспокоить» — команды «\(MacControl.focusOn)» и «\(MacControl.focusOff)» в приложении «Команды»")
                .font(.mono(7)).foregroundStyle(.white.opacity(0.35)).fixedSize(horizontal: false, vertical: true)
            section("ОТВЕТЫ ВЕРЕ · ДЕЙСТВУЮТ, ПОКА ОНА СПРОСИЛА", Theme.ok)
            row(Self.answers.approvalYes, "разрешение агенту — «Разрешила.»", nil)
            row(Self.answers.approvalNo, "— «Запретила.»", nil)
            row(Self.answers.summaryYes, "«Рассказать?» (сводка) — рассказать", nil)
            row(Self.answers.summaryLater, "— потом: снова вечером, с 18:00, или завтра", nil)
            row("да / нет", "«Усыпить Мак?» — усыпить или нет", nil)
            Text("Вера неактивна — на «Рассказать?» 25 с слушает только эти ответы и активной не становится. Уточнение (clarify) — только карточкой в разговоре MacBook")
                .font(.mono(7)).foregroundStyle(.white.opacity(0.35)).fixedSize(horizontal: false, vertical: true)
            section("РУКИ МАКА · ЗОВЁТ ЯДРО (vera-mac)", Theme.hermes)
            ForEach(MacTool.allCases, id: \.rawValue) { t in
                row("\(t.rawValue) · \(t.title)", t.actions.map(\.name).joined(separator: " · "),
                    voice?.chat.board.pulse.stats.tools[t.rawValue]?.calls ?? (voice == nil ? nil : 0))
                    .help(t.actions.map { "\($0.name) — \($0.does)" }.joined(separator: "\n"))
            }
            section("КЛАВИШИ И КНОПКИ", Theme.session)
            row("⌘L", "Вера активна / неактивна", nil)
            row("Esc", "убрать слой над доской", nil)
            row("◉ ✦ 🔊 под сферой", "запись фона · Вера · голос; «замолчать» — пока говорит", nil)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .partFrame(Theme.vera)
    }

    /// The answers' phrases, whole, from the tables (the summary's own words first, then the shared yes / no).
    static var answers: (approvalYes: String, approvalNo: String, summaryYes: String, summaryLater: String) {
        let j = { (a: [String]) in a.joined(separator: " / ") }
        return (j(VoiceApproval.yes), j(VoiceApproval.no),
                j(SummaryAnswer.yesWords.filter { !VoiceApproval.yes.contains($0) } + ["да"]) + " и все «да» выше",
                j(SummaryAnswer.laterWords.filter { !VoiceApproval.no.contains($0) } + ["нет"]) + " и все «нет» выше")
    }

    private func section(_ title: String, _ color: Color) -> some View {
        Text(title).font(.mono(7.5, .bold)).foregroundStyle(color.opacity(0.85)).padding(.top, 3)
    }

    private func row(_ said: String, _ does: String, _ count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(said).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Text(does).font(.mono(7.5)).foregroundStyle(.white.opacity(0.55)).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 230, alignment: .trailing)
            if let count {
                Text(count == 0 ? "·" : "\(count)").font(.mono(8.5, .bold)).foregroundStyle(count == 0 ? .white.opacity(0.3) : Theme.vera)
                    .frame(width: 16, alignment: .trailing)
            }
        }
    }
}
