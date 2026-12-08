import Foundation
import Testing
@testable import VeraMusic

@Suite struct MusicCollectionTests {
    func track(_ name: String, id: String?, album: String? = nil, playable: Bool = true) -> LibraryTrack {
        LibraryTrack(url: URL(fileURLWithPath: "/m/\(name).flac"), title: name, artist: "A", album: "Al", format: "FLAC",
                     seconds: 200, year: nil, artists: ["A"], added: .distantPast, mirrored: false,
                     yandexId: id, albumId: album, playable: playable)
    }

    @Test func decodesTheCoreReply() throws {
        let json = #"""
        {"ok": true, "likes": ["2", "1"], "albums": [{"id": "9", "title": "T", "artist": "A", "year": 2020, "count": 3}],
                     "artists": [{"id": "5", "name": "Miyagi & Эндшпиль", "genres": "rap"}],
                     "playlists": [{"name": "Мотивация", "tracks": [{"id": "1", "artist": "A", "title": "x", "album_id": "9"}, {"id": "7"}]}],
                     "requested": {"9": {"t": 1.0, "added": 2}}}
        """#
        let c = try JSONDecoder().decode(MusicCollection.self, from: Data(json.utf8))
        #expect(c.likes == ["2", "1"])
        #expect(c.albums.first?.count == 3)
        #expect(c.requested["9"] != nil)
        #expect(c.isFavorite(artist: "miyagi & эндшпиль"))
    }

    @Test func laysOverTheLibrary() {
        let a = track("a", id: "1", album: "9"), b = track("b", id: "2", album: "9"), own = track("own", id: nil)
        let lib = MusicLibrary([a, b, own])
        let c = MusicCollection(likes: ["2", "1", "404"], albums: [.init(id: "9", title: "T", artist: "A", year: nil, count: 5)],
                                playlists: [.init(name: "P", tracks: [.init(id: "1", artist: nil, title: nil), .init(id: "3", artist: nil, title: nil)])])
        let v = CollectionView(c, library: lib)
        #expect(v.liked.map(\.yandexId) == ["2", "1"])
        #expect(v.playlist(c.playlists[0]).tracks == [a])
        #expect(v.playlist(c.playlists[0]).missing == 1)
        #expect(v.album(c.albums[0]).tracks.count == 2)
        #expect(v.album(c.albums[0]).total == 5)
        #expect(c.isLiked(a) && !c.isLiked(own))
    }

    @Test func brokenAreTheUnplayable() {
        let lib = MusicLibrary([track("ok", id: "1"), track("bad", id: "2", playable: false)])
        #expect(lib.broken.map(\.title) == ["bad"])
    }

    @Test func entryReadsIdsAsTextOrNumbers() throws {
        let e = try JSONDecoder().decode([MusicSources.Entry].self, from: Data(#"[{"file": "x.flac", "id": 12, "album_id": "34", "year": "2019-01"}]"#.utf8))
        #expect(e[0].id == "12" && e[0].albumId == "34" && e[0].year == 2019)
    }
}
