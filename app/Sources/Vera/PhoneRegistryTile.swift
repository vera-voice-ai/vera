import Foundation
import HermesBridge
import PhoneWire
import VeraListen
import SwiftUI

/// The iPhone's registry, between the phone and Vera-core — on the path the tool calls travel: Hermes' tools that reach
/// the phone (plugin vera-phone) with today's calls from the pulse, and the phone's own quick commands «Вера, …» (done
/// on the phone, without Hermes) with today's counts from the phone's ear journal in the core. Both tables are
/// the ones the code runs (`PhoneTool`, `QuickCommand` in PhoneWire) — the board cannot list what does not work.
struct PhoneRegistryTile: View {
    let model: BoardModel

    var body: some View {
        TimelineView(.every(5)) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(Theme.vera).frame(width: 8, height: 8)
                    Text("Команды iPhone").font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                    Text("iphone/registry").font(.mono(8)).foregroundStyle(.white.opacity(0.45))
                    Spacer()
                }
                HStack(alignment: .top, spacing: 12) {
                    tools(ctx.date).frame(maxWidth: .infinity, alignment: .topLeading)
                    quick.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .partFrame(Theme.vera)
        }
    }

    /// Hermes → iPhone: each tool, today's calls (errors in orange) and when the last one was.
    private func tools(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("HERMES → IPHONE · vera-phone").font(.mono(7.5, .bold)).foregroundStyle(Theme.hermes.opacity(0.85))
            ForEach(PhoneTool.allCases, id: \.self) { t in
                let s = model.pulse.stats.tools[t.rawValue]
                HStack(spacing: 5) {
                    Text(t.rawValue.replacingOccurrences(of: "phone_", with: "")).font(.mono(9, .semibold)).foregroundStyle(Theme.tool)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(s.map { "\($0.calls)\($0.errors > 0 ? " · ✕\($0.errors)" : "") · \(Format.ago($0.lastAt, now: now))" } ?? "·")
                        .font(.mono(8)).foregroundStyle(s?.errors ?? 0 > 0 ? Theme.warn : .white.opacity(s == nil ? 0.3 : 0.6)).lineLimit(1)
                }
                .help(t.title)
            }
            Text("сегодня, из пульса · наведи — что делает").font(.mono(7)).foregroundStyle(.white.opacity(0.35))
        }
    }

    /// «Вера, …» on the phone: the first words of each command, how it answers, today's count.
    private var quick: some View {
        let counts = PhoneQuickJournal.counts
        return VStack(alignment: .leading, spacing: 2) {
            Text("«ВЕРА, …» · НА ТЕЛЕФОНЕ БЕЗ HERMES").font(.mono(7.5, .bold)).foregroundStyle(Theme.vera.opacity(0.85))
            ForEach(QuickCommand.shown, id: \.self) { c in
                HStack(spacing: 4) {
                    Text((QuickCommand.table[c] ?? []).prefix(2).joined(separator: " / ")).font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(c.answer).font(.mono(7.5)).foregroundStyle(c.isMusic ? Theme.vera : Theme.ok)
                    Text(counts.commands[c].map(String.init) ?? "·").font(.mono(8.5, .bold))
                        .foregroundStyle(counts.commands[c] == nil ? .white.opacity(0.3) : Theme.vera).frame(width: 14, alignment: .trailing)
                }
                .help("\(c.title): " + (QuickCommand.table[c] ?? []).joined(separator: " / "))
            }
            Text(counts.misses == 0 ? "не команд сегодня не было" : "не команда («\(QuickCommand.notFound)»): \(counts.misses)")
                .font(.mono(7)).foregroundStyle(counts.misses == 0 ? .white.opacity(0.35) : Theme.warn).lineLimit(1)
            Text("ГОЛОСОМ И КНОПКОЙ").font(.mono(7.5, .bold)).foregroundStyle(Theme.vera.opacity(0.85)).padding(.top, 3)
            other("«\(WakePhrase.shown)»", "активна — всё в Hermes")
            other("заговори поверх", "Вера замолкает")
            other("кнопка гарнитуры", "стоп · активна ↔ ждёт")
            other("ответы Вере", "только на Маке")
        }
    }

    private func other(_ said: String, _ does: String) -> some View {
        HStack(spacing: 4) {
            Text(said).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            Spacer(minLength: 2)
            Text(does).font(.mono(7.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }
    }
}

/// Today's quick commands from the phone's ear journal, as the core counts it (`plugin.vera-phone.board`, read by
/// `PhoneModel` every 20 s): the phone sends its journal to the core itself.
enum PhoneQuickJournal {
    struct Counts: Sendable { var commands: [QuickCommand: Int] = [:]; var misses = 0 }
    @MainActor static var counts = Counts()
}
