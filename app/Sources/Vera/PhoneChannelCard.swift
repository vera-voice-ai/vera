import HermesBridge
import SwiftUI

/// The iPhone channel in «Разговоры» (ours — dashed, pink): its own Hermes session «iPhone». The phone talks to the core
/// itself; the Mac watches the same session through its own link to the core and shows its last replies.
struct PhoneChannelCard: View {
    let phone: PhoneModel
    static let shownLines = 4

    var body: some View {
        let running = phone.chat.transcript.running
        let state: (String, Color) = {
            if running { return ("думает", Theme.llm) }
            if phone.summary.online { return ("телефон с ядром", Theme.ok) }
            return ("телефон не на связи", .white.opacity(0.55))
        }()
        let lines = TelegramChannelCard.lines(phone.chat.transcript).suffix(Self.shownLines)
        VStack(alignment: .leading, spacing: 5) {
            ChannelHeader(icon: "iphone", title: "iPhone", tag: "сессия Hermes · телефон напрямую в ядро", color: Theme.vera,
                          state: state.0, stateColor: state.1)
            if lines.isEmpty {
                Text("переписки с телефона ещё нет").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
            }
            TailStack(spacing: 5) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(l.who == "бот" ? "Hermes" : l.who).font(.mono(9, .semibold)).foregroundStyle(l.color).frame(width: 44, alignment: .leading)
                        Text(l.text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                }
            }
            .frame(maxHeight: .infinity).clipped()
            Text(footer).font(.mono(8)).foregroundStyle(.white.opacity(0.42)).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.vera.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: Theme.ourDash)))
    }

    private var footer: String {
        var parts = ["WebSocket · Cloudflare Access"]
        if let seen = phone.summary.seen { parts.append("телефон был \(Format.ago(seen.timeIntervalSince1970, now: Date()))") }
        parts.append("ответы на вопросы агента — здесь, на Маке")
        return parts.joined(separator: " · ")
    }
}
