import Combine
import Foundation

/// The "Inspired by" playlist under Now Playing: the AI curates it from the song that's playing
/// (see musie-api's /inspired), and it changes with the song. While songs from the list are playing
/// it stays put, and the next songs are looked up on YouTube a couple at a time, just before
/// they're needed, so the daily YouTube quota goes to songs that are actually played.
@MainActor
final class InspiredModel: ObservableObject {
    @Published private(set) var playlist: InspiredPlaylist?
    @Published private(set) var loading = false
    @Published private(set) var failed: String?
    /// The song in `playlist` that's playing now, if any.
    @Published private(set) var playingIndex: Int?
    /// The song being looked up on YouTube after a tap.
    @Published private(set) var starting: Int?
    /// Songs YouTube had no official video for.
    @Published private(set) var unavailable: Set<Int> = []

    /// Only fetch while Now Playing is on screen: no AI calls for a list nobody sees.
    var visible = false {
        didSet { if visible && !oldValue { refresh() } }
    }
    /// How long to wait for Apple's clean song name before asking with YouTube's title.
    var albumWait: Duration = .milliseconds(1500)

    private let api: MusieAPI
    private let cache: InspiredCache
    private weak var player: PlayerController?
    private var seedKey: String?
    private var fetchTask: Task<Void, Never>?
    private var extendTask: Task<Void, Never>?
    /// Video id → song index, for songs of `playlist` that were found on YouTube.
    private var indexOfVideo: [String: Int] = [:]
    /// The furthest song index queued so far.
    private var lastQueued = -1
    private var current: (pick: Pick?, album: AlbumInfo?) = (nil, nil)
    private var bag: Set<AnyCancellable> = []
    /// Called for each song queued, before it plays, with the video found and the song it is.
    var onQueued: (@MainActor (Pick, InspiredSong) -> Void)?

    init(api: MusieAPI, player: PlayerController, cache: InspiredCache) {
        self.api = api
        self.cache = cache
        self.player = player
        // @Published sends the new value before the property changes, so use what is sent.
        player.$queue.map(\.current).removeDuplicates()
            .combineLatest(player.$album.removeDuplicates())
            .sink { [weak self] pick, album in
                self?.songChanged(pick, album: album)
            }
            .store(in: &bag)
        // When the queue runs out, carry on with the AI playlist.
        // (Not after a playlist the listener chose: it simply ends.)
        player.onQueueEnd = { [weak self, weak player] in
            guard player?.queue.playlist == nil else { return false }
            return self?.continueFromList() ?? false
        }
    }

    /// The playlist song that follows what's playing: the next one in the list when a song from it is
    /// playing, otherwise its first song.
    var nextIndex: Int? {
        guard let list = playlist else { return nil }
        var i = (playingIndex ?? -1) + 1
        while i < list.songs.count, unavailable.contains(i) { i += 1 }
        return i < list.songs.count ? i : nil
    }

    var nextSong: InspiredSong? { nextIndex.map { playlist!.songs[$0] } }

    /// Plays the next playlist song. False when there is none.
    func continueFromList() -> Bool {
        guard let i = nextIndex, starting == nil else { return false }
        play(at: i)
        return true
    }

    /// The song and artist the playlist is built from: Apple's names when known, else YouTube's.
    static func seed(for pick: Pick, album: AlbumInfo?) -> (title: String, artist: String) {
        if let album { return (album.title, album.artist) }
        let guess = AlbumMatch.guess(title: pick.track.title, channel: pick.track.channel)
        return (guess.song, guess.artist)
    }

    static func key(_ title: String, _ artist: String) -> String {
        "\(AlbumMatch.words(artist).sorted().joined(separator: " "))|\(AlbumMatch.words(title).sorted().joined(separator: " "))"
    }

    func songChanged(_ pick: Pick?, album: AlbumInfo?) {
        current = (pick, album)
        if let pick, let i = indexOfVideo[pick.id] {
            // A song from the list: keep the list and line up the next ones.
            playingIndex = i
            extendIfNeeded(after: i)
            return
        }
        playingIndex = nil
        refresh()
    }

    func refresh() {
        guard visible, let pick = current.pick, indexOfVideo[pick.id] == nil else { return }
        let album = current.album
        let (title, artist) = Self.seed(for: pick, album: album)
        guard !title.isEmpty, !artist.isEmpty else { return }
        let key = Self.key(title, artist)
        if key == seedKey, playlist != nil || loading { return }
        fetchTask?.cancel()
        // Saved on the device from an earlier play: show it now, no call at all.
        if let saved = cache.list(for: key) {
            seedKey = key
            loading = false
            failed = nil
            show(saved)
            return
        }
        // A new song: drop the last song's list at once rather than show it under this one.
        if playlist != nil, playingIndex == nil {
            extendTask?.cancel()
            extendTask = nil
            playlist = nil
            indexOfVideo = [:]
            unavailable = []
            lastQueued = -1
        }
        seedKey = nil
        loading = true
        failed = nil
        let wait = album == nil ? albumWait : .zero
        fetchTask = Task { [weak self] in
            // Apple's name usually lands within a second; it makes a better seed than a video title.
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            self.seedKey = key
            self.loading = true
            self.failed = nil
            do {
                let list = try await self.api.inspired(title: title, artist: artist)
                guard !Task.isCancelled else { return }
                self.cache.save(list, for: key)
                self.show(list)
            } catch {
                guard !Task.isCancelled else { return }
                self.failed = error.localizedDescription
                self.seedKey = nil
            }
            self.loading = false
        }
    }

    private func show(_ list: InspiredPlaylist) {
        extendTask?.cancel()
        extendTask = nil
        playlist = list
        indexOfVideo = [:]
        unavailable = []
        lastQueued = -1
        playingIndex = nil
    }

    /// Plays song `index` and lines up the next few from the list.
    func play(at index: Int) {
        guard let list = playlist, list.songs.indices.contains(index), starting == nil else { return }
        extendTask?.cancel()
        extendTask = nil
        starting = index
        let songs = Array(list.songs[index...].prefix(3))
        Task { [weak self] in
            guard let self else { return }
            defer { self.starting = nil }
            do {
                let found = try await self.api.playInspired(songs)
                guard self.playlist == list else { return }
                let picks = self.record(found, from: index, count: songs.count, in: list)
                guard !picks.isEmpty else {
                    self.failed = "Couldn't find an official video for “\(list.songs[index].title)”."
                    return
                }
                self.failed = nil
                self.player?.play(picks, startAt: 0, mode: .sequential, query: nil)
            } catch {
                self.failed = error.localizedDescription
            }
        }
    }

    /// Notes which videos belong to which songs; returns the picks in list order.
    private func record(_ found: InspiredPlay, from start: Int, count: Int, in list: InspiredPlaylist) -> [Pick] {
        let missing = Set(found.missing.map { "\($0.title)|\($0.artist)".lowercased() })
        var picks = found.picks.makeIterator()
        var out: [Pick] = []
        for i in start..<min(start + count, list.songs.count) {
            let song = list.songs[i]
            if missing.contains(song.id) {
                unavailable.insert(i)
            } else if let pick = picks.next() {
                indexOfVideo[pick.id] = i
                onQueued?(pick, song)
                out.append(pick)
            }
        }
        lastQueued = max(lastQueued, start + count - 1)
        return out
    }

    /// When fewer than two songs from the list are left in the queue, looks up the next two.
    private func extendIfNeeded(after index: Int) {
        guard let list = playlist, extendTask == nil, let player else { return }
        let queuedAhead = (index + 1...max(index + 1, lastQueued)).filter { indexOfVideo.values.contains($0) }.count
        guard queuedAhead < 2, lastQueued + 1 < list.songs.count else { return }
        let start = lastQueued + 1
        let songs = Array(list.songs[start...].prefix(2))
        extendTask = Task { [weak self] in
            guard let api = self?.api else { return }
            let found = try? await api.playInspired(songs)
            guard !Task.isCancelled, let self else { return }
            self.extendTask = nil
            guard let found, self.playlist == list else { return }
            let picks = self.record(found, from: start, count: songs.count, in: list)
            player.append(picks)
            // Every song in that batch was missing: try the next ones.
            if picks.isEmpty, let i = self.playingIndex { self.extendIfNeeded(after: i) }
        }
    }
}
