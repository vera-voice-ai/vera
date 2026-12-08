import Foundation

/// The owner's Yandex Music collection, taken once (2026-11-24) and kept by the core (plugin vera-music, RPC
/// `plugin.vera-music.collection`): the likes — shared by the Mac and the phone from then on, — the liked albums and
/// artists and his own playlists in their order. Tracks are matched to the library by their Yandex id (the catalog's
/// `id`); what the library does not have yet shows as missing. The sync only adds: nothing leaves the library because
/// Yandex does not have it.
public struct MusicCollection: Codable, Sendable, Equatable {
    public struct Album: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let artist: String
        public let year: Int?
        public let count: Int
    }
    public struct Artist: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
    }
    public struct Item: Codable, Sendable, Equatable {
        public let id: String
        public let artist: String?
        public let title: String?
    }
    public struct Playlist: Codable, Sendable, Equatable, Identifiable {
        public let name: String
        public let tracks: [Item]
        public var id: String { name }
    }

    public var likes: [String]
    public var albums: [Album]
    public var artists: [Artist]
    public var playlists: [Playlist]
    /// Albums asked for with «скачать альбом»: id → when.
    public var requested: [String: Requested]
    public struct Requested: Codable, Sendable, Equatable { public let t: Double? }

    public init(likes: [String] = [], albums: [Album] = [], artists: [Artist] = [], playlists: [Playlist] = [],
                requested: [String: Requested] = [:]) {
        self.likes = likes; self.albums = albums; self.artists = artists; self.playlists = playlists; self.requested = requested
    }

    enum CodingKeys: String, CodingKey { case likes, albums, artists, playlists, requested }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        likes = (try? c.decode([String].self, forKey: .likes)) ?? []
        albums = (try? c.decode([Album].self, forKey: .albums)) ?? []
        artists = (try? c.decode([Artist].self, forKey: .artists)) ?? []
        playlists = (try? c.decode([Playlist].self, forKey: .playlists)) ?? []
        requested = (try? c.decode([String: Requested].self, forKey: .requested)) ?? [:]
    }

    public func isLiked(_ t: LibraryTrack) -> Bool { t.yandexId.map(likes.contains) ?? false }

    /// A liked artist plays on the track (by name, as the library splits artists).
    public func isFavorite(artist name: String) -> Bool { artists.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
}

/// The collection laid over the library: what of it is here, what is missing.
public struct CollectionView: Sendable {
    public let collection: MusicCollection
    public let library: MusicLibrary
    private let byId: [String: LibraryTrack]

    public init(_ collection: MusicCollection, library: MusicLibrary) {
        self.collection = collection; self.library = library
        byId = Dictionary(library.tracks.compactMap { t in t.yandexId.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
    }

    /// «Мне нравится»: the liked tracks the library has, in the likes' order (newest first).
    public var liked: [LibraryTrack] { collection.likes.compactMap { byId[$0] } }

    /// A playlist: the tracks here in its order, and how many of its tracks are missing.
    public func playlist(_ p: MusicCollection.Playlist) -> (tracks: [LibraryTrack], missing: Int) {
        let have = p.tracks.compactMap { byId[$0.id] }
        return (have, p.tracks.count - have.count)
    }

    /// A liked album: its tracks here (by the album's id, in file order) and of how many.
    public func album(_ a: MusicCollection.Album) -> (tracks: [LibraryTrack], total: Int) {
        let have = library.tracks.filter { $0.albumId == a.id }
            .sorted { MusicLibrary.before($0.url.lastPathComponent, $1.url.lastPathComponent) }
        return (have, max(a.count, have.count))
    }

    /// The liked artists with the tracks the library has of them.
    public func artist(_ a: MusicCollection.Artist) -> [LibraryTrack] { library.artist(named: a.name)?.tracks ?? [] }
}

extension MusicLibrary {
    /// Files that do not open (empty, broken, not audio) — both players skip them.
    public var broken: [LibraryTrack] { tracks.filter { !$0.playable } }
}
