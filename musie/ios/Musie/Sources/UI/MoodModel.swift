import Combine
import SwiftUI

/// One mood on the Mood screen. The id is what the server knows it by (musie-api's MOODS).
struct Mood: Identifiable, Hashable {
    let id: String
    let name: String
    let tagline: String
    let top: UInt32
    let bottom: UInt32
    let symbol: String

    var colors: [Color] { [Color(UIColor(hex: top)), Color(UIColor(hex: bottom))] }

    static let all: [Mood] = [
        Mood(id: "chill", name: "Chill", tagline: "Slow, warm, easy", top: 0x2BB3A3, bottom: 0x3B3F9E, symbol: "leaf.fill"),
        Mood(id: "focus", name: "Focus", tagline: "Steady, few words", top: 0x3D5A80, bottom: 0x21A0C4, symbol: "scope"),
        Mood(id: "happy", name: "Happy", tagline: "Bright and bouncy", top: 0xFFB238, bottom: 0xFF5D8F, symbol: "sun.max.fill"),
        Mood(id: "heartbreak", name: "Heartbreak", tagline: "For the 2am feelings", top: 0x7B4BD1, bottom: 0x1D2B6B, symbol: "heart.slash.fill"),
        Mood(id: "workout", name: "Workout", tagline: "Fast, loud, no breaks", top: 0xFF7A18, bottom: 0xD7263D, symbol: "flame.fill"),
        Mood(id: "romance", name: "Romance", tagline: "Close and slow", top: 0xFF6F91, bottom: 0x7A2A6B, symbol: "heart.fill"),
        Mood(id: "party", name: "Party", tagline: "Turn it up", top: 0xE83FB0, bottom: 0xFF8A00, symbol: "sparkles"),
        Mood(id: "latenight", name: "Late Night", tagline: "City lights, low volume", top: 0x3A2D8F, bottom: 0x0F0A24, symbol: "moon.stars.fill"),
        Mood(id: "roadtrip", name: "Road Trip", tagline: "Windows down singalongs", top: 0xF7B733, bottom: 0x2F80ED, symbol: "car.fill"),
        Mood(id: "rainy", name: "Rainy Day", tagline: "Soft and grey", top: 0x6B7A8F, bottom: 0x2C3E50, symbol: "cloud.rain.fill"),
        Mood(id: "confidence", name: "Confidence", tagline: "Main character energy", top: 0xF9D423, bottom: 0xE1306C, symbol: "crown.fill"),
        Mood(id: "throwback", name: "Throwback", tagline: "The ones you grew up on", top: 0x11998E, bottom: 0xA8E063, symbol: "clock.arrow.circlepath"),
    ]

    static func named(_ id: String) -> Mood? { all.first { $0.id == id } }
}

/// Mood playlists: the AI curates one per mood (see musie-api's /moods/playlist), and every play
/// teaches it. A song listened to past halfway counts as played, one skipped in under 30 seconds as
/// skipped, and liking a song while it plays counts most; every few signals the next list for that
/// mood is curated again around them. Songs are looked up on YouTube a few at a time, just before
/// they're needed, like "Inspired by".
@MainActor
final class MoodModel: ObservableObject {
    /// The mood on screen.
    @Published private(set) var moodId: String?
    @Published private(set) var playlist: MoodPlaylist?
    @Published private(set) var loading = false
    @Published private(set) var failed: String?
    /// The song of the shown playlist that's playing now, if any.
    @Published private(set) var playingIndex: Int?
    @Published private(set) var starting: Int?
    @Published private(set) var unavailable: Set<Int> = []

    /// Signals since a mood's list was last curated. At `retuneEvery` the list is curated again.
    private(set) var pendingSignals: [String: Int] = [:]
    let retuneEvery = 3

    private let api: MusieAPI
    private weak var player: PlayerController?
    private var lists: [String: MoodPlaylist] = [:]
    private var loadTask: Task<Void, Never>?
    private var extendTask: Task<Void, Never>?
    /// The mood whose songs are in the queue, and which song each video is.
    private var activeMood: String?
    private var activeList: MoodPlaylist?
    private var indexOfVideo: [String: Int] = [:]
    private var lastQueued = -1
    /// Every mood song played this session: video id → mood and song, for feedback.
    private var moodSongs: [String: (mood: String, song: InspiredSong)] = [:]
    private var signalled: Set<String> = []
    /// The mood song playing and how far into it the listener got.
    private var tracking: (videoId: String, furthest: Double, duration: Double)?
    private var bag: Set<AnyCancellable> = []

    init(api: MusieAPI, player: PlayerController) {
        self.api = api
        self.player = player
        player.$queue.map(\.current?.id).removeDuplicates()
            .sink { [weak self] id in self?.songChanged(to: id) }
            .store(in: &bag)
        player.$currentTime
            .combineLatest(player.$duration)
            .sink { [weak self] time, duration in self?.progress(time, duration) }
            .store(in: &bag)
    }

    var mood: Mood? { moodId.flatMap(Mood.named) }

    /// How a play went: past halfway (or to the end) is played, under 30 seconds is skipped, and
    /// anything between says nothing.
    static func signal(furthest: Double, duration: Double) -> MoodSignal? {
        if duration > 0, furthest >= duration * 0.5 || furthest >= duration - 3 { return .played }
        if furthest < 30 { return .skipped }
        return nil
    }

    // MARK: Showing a mood

    /// Shows a mood's playlist: the one already loaded, unless enough plays came in to curate it again.
    func open(_ id: String) {
        guard Mood.named(id) != nil else { return }
        let changed = moodId != id
        moodId = id
        failed = nil
        let retune = (pendingSignals[id] ?? 0) >= retuneEvery && activeMood != id
        if let list = lists[id], !retune {
            if changed || playlist != list { show(list) }
            return
        }
        load(id, fresh: false)
    }

    /// New picks for the mood on screen.
    func freshPicks() {
        guard let id = moodId else { return }
        load(id, fresh: true)
    }

    private func load(_ id: String, fresh: Bool) {
        loadTask?.cancel()
        loading = true
        failed = nil
        if lists[id] == nil { playlist = nil; playingIndex = nil; unavailable = [] }
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.api.moodPlaylist(mood: id, fresh: fresh)
                guard !Task.isCancelled else { return }
                self.lists[id] = list
                self.pendingSignals[id] = 0
                if self.moodId == id { self.show(list) }
            } catch {
                guard !Task.isCancelled else { return }
                if self.moodId == id { self.failed = error.localizedDescription }
            }
            if self.moodId == id { self.loading = false }
        }
    }

    private func show(_ list: MoodPlaylist) {
        playlist = list
        loading = false
        if activeMood == moodId, activeList == list {
            unavailable = unavailableActive
            playingIndex = player?.current.flatMap { indexOfVideo[$0.id] }
        } else {
            unavailable = []
            playingIndex = nil
        }
    }

    private var unavailableActive: Set<Int> = []

    // MARK: Playing

    /// Plays song `index` of the mood on screen and lines up the next few.
    func play(at index: Int) {
        guard let id = moodId, let list = playlist, list.songs.indices.contains(index), starting == nil else { return }
        extendTask?.cancel()
        extendTask = nil
        starting = index
        let songs = Array(list.songs[index...].prefix(3))
        Task { [weak self] in
            guard let self else { return }
            defer { self.starting = nil }
            do {
                let found = try await self.lookUp(songs)
                guard self.playlist == list else { return }
                if self.activeList != list {
                    self.activeMood = id
                    self.activeList = list
                    self.indexOfVideo = [:]
                    self.unavailableActive = []
                    self.lastQueued = -1
                }
                let picks = self.record(found, from: index, count: songs.count)
                self.unavailable = self.unavailableActive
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

    /// Plays the mood from its first song.
    func playAll() {
        guard let list = playlist else { return }
        if let first = list.songs.indices.first(where: { !unavailable.contains($0) }) { play(at: first) }
    }

    /// The songs' videos: liked songs carry their own; any other is looked up on the server.
    private func lookUp(_ songs: [InspiredSong]) async throws -> InspiredPlay {
        if songs.allSatisfy({ $0.videoId != nil }) {
            return InspiredPlay(picks: songs.map { s in
                Pick(track: Track(videoId: s.videoId!, title: s.title, channel: s.artist, thumbnailUrl: s.artworkUrl, durationSeconds: s.durationSeconds), scorecard: nil)
            }, missing: [])
        }
        return try await api.playInspired(songs)
    }

    private func record(_ found: InspiredPlay, from start: Int, count: Int) -> [Pick] {
        guard let list = activeList, let mood = activeMood else { return [] }
        let missing = Set(found.missing.map { "\($0.title)|\($0.artist)".lowercased() })
        var picks = found.picks.makeIterator()
        var out: [Pick] = []
        for i in start..<min(start + count, list.songs.count) {
            let song = list.songs[i]
            if missing.contains(song.id) {
                unavailableActive.insert(i)
            } else if let pick = picks.next() {
                indexOfVideo[pick.id] = i
                moodSongs[pick.id] = (mood, song)
                out.append(pick)
            }
        }
        lastQueued = max(lastQueued, start + count - 1)
        return out
    }

    private func extendIfNeeded(after index: Int) {
        guard let list = activeList, extendTask == nil, let player else { return }
        let queuedAhead = (index + 1...max(index + 1, lastQueued)).filter { indexOfVideo.values.contains($0) }.count
        guard queuedAhead < 2, lastQueued + 1 < list.songs.count else { return }
        let start = lastQueued + 1
        let songs = Array(list.songs[start...].prefix(2))
        extendTask = Task { [weak self] in
            guard let self else { return }
            let found = try? await self.lookUp(songs)
            guard !Task.isCancelled else { return }
            self.extendTask = nil
            guard let found, self.activeList == list else { return }
            let picks = self.record(found, from: start, count: songs.count)
            if self.playlist == list { self.unavailable = self.unavailableActive }
            player.append(picks)
            if picks.isEmpty, let i = self.indexOfVideo[player.current?.id ?? ""] { self.extendIfNeeded(after: i) }
        }
    }

    // MARK: Learning from plays

    private func songChanged(to id: String?) {
        // Judge the song that just stopped.
        if let t = tracking, t.videoId != id { judge(t) }
        tracking = nil
        guard let id, moodSongs[id] != nil else {
            playingIndex = nil
            return
        }
        tracking = (id, 0, 0)
        if let i = indexOfVideo[id] {
            if activeList == playlist { playingIndex = i }
            extendIfNeeded(after: i)
        }
    }

    private func progress(_ time: Double, _ duration: Double) {
        guard var t = tracking, player?.current?.id == t.videoId else { return }
        t.furthest = max(t.furthest, time)
        if duration > 0 { t.duration = duration }
        tracking = t
        // Listened through: count it now rather than wait for the next song.
        if let signal = Self.signal(furthest: t.furthest, duration: t.duration), signal == .played { send(.played, for: t.videoId) }
    }

    private func judge(_ t: (videoId: String, furthest: Double, duration: Double)) {
        guard let signal = Self.signal(furthest: t.furthest, duration: t.duration) else { return }
        send(signal, for: t.videoId)
    }

    /// A song from an AI playlist of new songs ("Your Mix", a typed mood, "Inspired by"): its play,
    /// skip or like teaches the next such playlist (musie-api's "mix" feedback). Call before it plays.
    func learn(from pick: Pick, title: String, artist: String) {
        guard moodSongs[pick.id] == nil else { return }
        moodSongs[pick.id] = (Self.mixFeedback, InspiredSong(title: title, artist: artist, year: nil, album: nil, artworkUrl: nil))
    }

    /// The feedback bucket for AI playlists of new songs (musie-api's MIX_FEEDBACK).
    static let mixFeedback = "mix"

    /// The listener liked a song: if it came from a mood, that mood learns it.
    func liked(_ pick: Pick) {
        guard moodSongs[pick.id] != nil else { return }
        send(.liked, for: pick.id)
    }

    private func send(_ signal: MoodSignal, for videoId: String) {
        guard let entry = moodSongs[videoId] else { return }
        let key = signal == .liked ? "\(videoId)|liked" : videoId
        guard !signalled.contains(key) else { return }
        signalled.insert(key)
        pendingSignals[entry.mood, default: 0] += 1
        let api = self.api
        Task { try? await api.moodFeedback(mood: entry.mood, title: entry.song.title, artist: entry.song.artist, signal: signal) }
    }
}
