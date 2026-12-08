import SwiftUI
import VeraKit
import VeraMusic

/// The player on the main screen: a compact strip under the navigator — the cover, the title with the progress line,
/// and three big buttons (back, play/pause, next) for a thumb in a glove.
struct PlayerCard: View {
    let music: Music
    static let stripHeight: CGFloat = 76

    var body: some View {
        HStack(spacing: 10) {
            if let t = music.current { playing(t) } else { empty }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glowCard(Palette.vera, on: music.playing)
    }

    @ViewBuilder private func playing(_ t: Music.Track) -> some View {
        ArtworkView(url: t.url, size: 52) {
            RoundedRectangle(cornerRadius: 11).fill(Palette.vera.opacity(0.3))
                .overlay(Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(Palette.ink.opacity(0.85)))
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Marquee(text: t.title, font: .system(size: 13, weight: .semibold))
                // ♥: unliking the playing track goes on to the next one.
                Button { music.toggleLike(t) } label: {
                    Image(systemName: music.isLiked(t) ? "heart.fill" : "heart").font(.system(size: 15))
                        .foregroundStyle(music.isLiked(t) ? Palette.vera : Palette.ink.opacity(0.5))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !t.artist.isEmpty { caption(t.artist) }
            progress(t)
        }
        .frame(maxWidth: .infinity)
        HStack(spacing: 0) {
            button("backward.fill", size: 20) { music.previous() }
            button(music.playing ? "pause.fill" : "play.fill", size: 28) { music.toggle() }
            button("forward.fill", size: 20) { music.next() }
        }
        .frame(width: 168)
    }

    @ViewBuilder private var empty: some View {
        Image(systemName: "music.note").font(.system(size: 22)).foregroundStyle(Palette.vera).frame(width: 52)
        VStack(alignment: .leading, spacing: 4) {
            Text("музыка").font(.system(size: 13, weight: .semibold))
            caption(music.tracks.isEmpty ? "нет файлов" : "\(music.tracks.count) в медиатеке")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !music.tracks.isEmpty { button("play.fill", size: 28) { music.toggle() }.frame(width: 56) }
    }

    private func progress(_ t: Music.Track) -> some View {
        TimelineView(.every(1)) { _ in
            let f = t.seconds > 0 ? min(1, max(0, music.position / t.seconds)) : 0
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.ink.opacity(0.12))
                    Capsule().fill(Palette.vera).frame(width: g.size.width * f)
                }
            }
            .frame(height: 3)
        }
        // Paused: the line does not move, so no need to tick.
        .transaction { if !music.playing { $0.animation = nil } }
    }


    private func caption(_ s: String) -> some View {
        Text(s).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.55)).lineLimit(1)
    }

    private func button(_ name: String, size: CGFloat = 19, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: size)).foregroundStyle(Palette.ink.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
