import SwiftUI
import VeraMusic

/// «Медиатека Веры» on the Mac — the same sections as the phone's «Музыка»: «Мне нравится» (the owner's Yandex likes,
/// shared with the phone), «Плейлисты» and «Альбомы» from the Yandex collection (what the library has of them, the rest
/// asked for from the core), «Исполнители», «Вся медиатека»; search; a track plays with the list it was picked from as
/// the queue. Opened from the «Музыка» column of the board, and inside the overlay panel.
struct MusicWindow: View {
    let music: MacMusic
    @State private var segment = Segment.liked
    @State private var path: [Drill] = []
    @State private var query = ""

    enum Segment: String, CaseIterable, Identifiable {
        case liked = "Мне нравится", playlists = "Плейлисты", albums = "Альбомы", artists = "Исполнители", library = "Вся медиатека"
        var id: String { rawValue }
    }

    enum Drill: Hashable {
        case artist(String)
        case album(name: String, artist: String)
        case playlist(String)
        case likedAlbum(String)
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private let noCollection = "коллекция Яндекса — в ядре; появится, когда Мак на связи с ядром"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(Theme.vera).frame(width: 8, height: 8)
                Text("Медиатека Веры").veraType(.title).foregroundStyle(Theme.textPrimary)
                Text("\(music.tracks.count) треков · та же, что на iPhone"
                     + (music.plays.total > 0 ? " · прослушиваний \(music.plays.total)" : "")).veraType(.data).foregroundStyle(Theme.textFaint)
                Spacer()
                CapsuleButton(text: "↻ обновить", color: Theme.vera) { Task { await music.scan() } }
                CapsuleButton(text: "папка", color: Theme.vera) { music.openFolder() }
            }
            brokenLine
            now
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textFaint)
                TextField("поиск: название, исполнитель, альбом", text: $query).textFieldStyle(.plain)
            }
            .padding(8).background(Theme.contourFill, in: RoundedRectangle(cornerRadius: 8))
            if let note = music.coreNote {
                Text(note).veraType(.caption).foregroundStyle(Theme.textFaint).lineLimit(2)
            }
            if let p = music.problem { Text(p).veraType(.caption).foregroundStyle(Theme.warn) }
            content
        }
        .padding(18)
        // No background of its own: it lies on the panel's glass (an opaque one showed its own corners under the title).
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: segment) { _, _ in path = [] }
    }

    /// «не открываются: N» — files the library found broken; the help lists their names.
    @ViewBuilder private var brokenLine: some View {
        let broken = music.library.broken
        if !broken.isEmpty {
            let names = broken.prefix(20).map { $0.url.lastPathComponent }
            let more = broken.count > names.count ? "\n… и ещё \(broken.count - names.count)" : ""
            Text("не открываются: \(broken.count)").veraType(.caption).foregroundStyle(Theme.warn)
                .help(names.joined(separator: "\n") + more)
        }
    }

    @ViewBuilder private var content: some View {
        if music.tracks.isEmpty {
            EmptyNote(text: "музыки ещё нет — Вера качает её в workspace/soulseek; появится здесь и на iPhone")
            Spacer()
        } else if searching {
            trackList(music.library.search(query))
        } else if let top = path.last {
            detail(top)
        } else {
            // Narrower than its labels the row scrolls: a system segmented picker keeps its width and pushed the whole
            // player past the panel's edges.
            ViewThatFits(in: .horizontal) {
                sections
                ScrollView(.horizontal, showsIndicators: false) { sections }
            }
            switch segment {
            case .liked: likedView
            case .playlists: playlistsView
            case .albums: albumsView
            case .artists: artistsView
            case .library: trackList(music.library.playlists.first?.tracks ?? [])
            }
        }
    }

    private var sections: some View {
        HStack(spacing: 6) {
            ForEach(Segment.allCases) { s in
                let on = s == segment
                Button { segment = s } label: {
                    Text(s.rawValue).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
                        .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(on ? Theme.vera.opacity(0.28) : .white.opacity(0.04), in: Capsule())
                        .overlay(Capsule().stroke(on ? Theme.vera.opacity(0.7) : .white.opacity(0.1), lineWidth: 0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var likedView: some View {
        if let view = music.collectionView {
            trackList(view.liked)
        } else {
            EmptyNote(text: noCollection)
        }
    }

    @ViewBuilder private var playlistsView: some View {
        if let c = music.collection, let view = music.collectionView {
            List(c.playlists) { p in
                let v = view.playlist(p)
                row(p.name, "есть \(v.tracks.count) из \(p.tracks.count)" + (v.missing > 0 ? " · докачивается" : ""),
                    icon: "music.note.list") { path.append(.playlist(p.name)) }
            }
            .scrollContentBackground(.hidden)
        } else {
            EmptyNote(text: noCollection)
        }
    }

    @ViewBuilder private var albumsView: some View {
        if let c = music.collection, let view = music.collectionView {
            List(c.albums) { a in
                let v = view.album(a)
                let have = v.tracks.count
                let asked = c.requested[a.id] != nil
                HStack(spacing: 8) {
                    row(a.title, [a.artist, a.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
                        + " · есть \(have) / \(v.total)", icon: "square.stack") { path.append(.likedAlbum(a.id)) }
                    if have < v.total {
                        if asked {
                            Text("в очереди").veraType(.data).foregroundStyle(Theme.textFaint)
                        } else {
                            CapsuleButton(text: "скачать альбом", color: Theme.vera) { music.requestAlbum(a) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        } else {
            List(music.library.albums) { a in
                row(a.name, [a.artist, a.year.map(String.init)].compactMap { $0 }.joined(separator: " · ") + " · \(a.count) тр.",
                    icon: "square.stack") { path.append(.album(name: a.name, artist: a.artist)) }
            }
            .scrollContentBackground(.hidden)
        }
    }

    /// Liked artists first (marked ★), then the rest in the library's order.
    @ViewBuilder private var artistsView: some View {
        let fav = music.collection
        let artists = music.library.artists.enumerated().sorted { x, y in
            let fx = fav?.isFavorite(artist: x.element.name) ?? false
            let fy = fav?.isFavorite(artist: y.element.name) ?? false
            return fx != fy ? fx : x.offset < y.offset
        }.map { $0.element }
        List(artists) { a in
            row(a.name, "\(a.count) тр.", icon: "person.wave.2",
                favorite: fav?.isFavorite(artist: a.name) ?? false) { path.append(.artist(a.name)) }
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func detail(_ d: Drill) -> some View {
        Button { path.removeLast() } label: { Label("назад", systemImage: "chevron.left") }
            .buttonStyle(.plain).foregroundStyle(Theme.vera)
        switch d {
        case .artist(let name):
            let tracks = music.library.artist(named: name)?.tracks ?? []
            Text(name).veraType(.title).foregroundStyle(Theme.textPrimary)
            let albums = music.library.albumsOf(artist: name)
            if !albums.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(albums) { a in
                            CapsuleButton(text: a.name, color: Theme.session) { path.append(.album(name: a.name, artist: a.artist)) }
                        }
                    }
                }
            }
            trackList(tracks)
        case .album(let name, let artist):
            Text("\(name) · \(artist)").veraType(.title).foregroundStyle(Theme.textPrimary)
            trackList(music.library.album(name, by: artist)?.tracks ?? [])
        case .playlist(let name):
            if let p = music.collection?.playlists.first(where: { $0.name == name }), let view = music.collectionView {
                Text(name).veraType(.title).foregroundStyle(Theme.textPrimary)
                trackList(view.playlist(p).tracks)
            } else {
                EmptyNote(text: noCollection)
            }
        case .likedAlbum(let id):
            if let a = music.collection?.albums.first(where: { $0.id == id }), let view = music.collectionView {
                Text("\(a.title) · \(a.artist)").veraType(.title).foregroundStyle(Theme.textPrimary)
                trackList(view.album(a).tracks)
            } else {
                EmptyNote(text: noCollection)
            }
        }
    }

    private func trackList(_ list: [LibraryTrack]) -> some View {
        List(list) { t in
            HStack(spacing: 10) {
                // The play button wraps the track's own line only; the heart, format and length stay outside it, so
                // their clicks are not taken by the row.
                Button { if t.playable { music.play(t, from: list) } } label: {
                    HStack(spacing: 10) {
                        ArtworkView(url: t.url, size: 34) {
                            RoundedRectangle(cornerRadius: 7).fill(Theme.vera.opacity(0.22))
                                .overlay(Image(systemName: "music.note").foregroundStyle(Theme.textSecondary))
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if music.current == t {
                                Image(systemName: music.playing ? "speaker.wave.2.fill" : "pause.fill").font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white).padding(3).background(Circle().fill(Theme.vera)).offset(x: 4, y: 4)
                            }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.system(size: 13, weight: music.current == t ? .semibold : .regular)).lineLimit(1)
                                .opacity(t.playable ? 1 : 0.4)
                            Text([t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                .veraType(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        }
                        Spacer()
                        if !t.playable {
                            Text("не открывается").font(.mono(8)).foregroundStyle(Theme.warn)
                        }
                        let n = music.playCount(t)
                        if n > 0 {
                            Text("▶ \(n)").veraType(.data).foregroundStyle(Theme.vera.opacity(0.8))
                                .help("прослушан \(n) \(MusicPanel.times(n)) — засчитывается половина трека или 4 минуты")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                heart(t)
                Text(t.format).veraType(.data).foregroundStyle(Theme.textFaint)
                Text(clock(t.seconds)).veraType(.data).foregroundStyle(Theme.textFaint)
            }
        }
        .scrollContentBackground(.hidden)
    }

    /// ♥ of a track: filled pink when it is liked (shared with the phone through the core). Only tracks from the
    /// Yandex catalog have an id to like by — for the owner's own files it is hidden.
    private func heart(_ t: LibraryTrack) -> some View {
        let on = music.isLiked(t)
        return Button { music.toggleLike(t) } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Theme.vera : Theme.textFaint)
        }
        .buttonStyle(.plain)
        .disabled(t.yandexId == nil)
        .opacity(t.yandexId == nil ? 0 : 1)
        .help(on ? "убрать из «Мне нравится»" : "в «Мне нравится» — на Маке и на iPhone")
    }

    private func row(_ title: String, _ sub: String, icon: String, favorite: Bool = false, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Theme.textFaint).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if favorite {
                            Text("★").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.vera)
                        }
                    }
                    Text(sub).veraType(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.textFaint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var now: some View {
        HStack(spacing: 12) {
            Button { music.previous() } label: { Image(systemName: "backward.fill") }.buttonStyle(.plain)
            Button { music.toggle() } label: { Image(systemName: music.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 26)) }
                .buttonStyle(.plain).foregroundStyle(Theme.vera)
            Button { music.next() } label: { Image(systemName: "forward.fill") }.buttonStyle(.plain)
            Button { music.toggleShuffle() } label: { Image(systemName: "shuffle") }.buttonStyle(.plain)
                .foregroundStyle(music.shuffling ? Theme.vera : Theme.textFaint).help(music.shuffling ? "случайно — вкл" : "случайно — выкл")
            Group {
                if let cover = music.cover {
                    Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.vera.opacity(0.22)).overlay(Image(systemName: "music.note").foregroundStyle(Theme.textSecondary))
                }
            }
            .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(music.current?.title ?? "ничего не играет").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(music.current.map { [$0.artist, $0.format].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "")
                    .veraType(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .layoutPriority(1)   // what plays is read first; the bar gives way
            SeekBar(music: music).frame(minWidth: 110)
            VStack(alignment: .trailing, spacing: 1) {
                Text("громкость \(Int((music.level * 100).rounded()))%")
                Text("ведёт Вера")
            }
            .veraType(.data).foregroundStyle(Theme.textFaint).lineLimit(1).fixedSize()
        }
        .padding(10)
        .partFrame(Theme.vera)
    }

    private func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
