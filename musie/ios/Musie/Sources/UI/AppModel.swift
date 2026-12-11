import Combine
import Foundation
import SwiftUI
import UIKit

/// Every place the click wheel can take you.
enum Screen: Hashable {
    case main
    case search
    case results(SearchResponse)
    case nowPlaying
    case moods
    case mood(String)
    case scorecard(Pick)
    case playlists
    case mixes
    case playlist(PlaylistDetail)
    case liked
    case history
    case settings
    case identify
    case friends
    case addFriend
    case friendName
    case profile
    case profileCovers
    case podcasts
    case podcastTop
    case podcastSearch
    case myShows
    case podcastShow(PodcastShow)
    case podcastEpisode

    var title: String {
        switch self {
        case .main: return "Musie"
        case .search: return "Search"
        case let .results(r): return r.playlistName
        case .nowPlaying: return "Now Playing"
        case .moods: return "Mood"
        case let .mood(id): return Mood.named(id)?.name ?? "Mood"
        case .scorecard: return "Song Info"
        case .playlists: return "Playlists"
        case .mixes: return "New Playlist"
        case let .playlist(p): return p.name
        case .liked: return "Liked Songs"
        case .history: return "History"
        case .settings: return "Settings"
        case .identify: return "Identify Song"
        case .friends: return "Friends"
        case .addFriend: return "Add a Friend"
        case .friendName: return "Your Name"
        case .profile: return "Music Profile"
        case .profileCovers: return "Wear a Cover"
        case .podcasts: return "Podcasts"
        case .podcastTop: return "Top Shows"
        case .podcastSearch: return "Search Podcasts"
        case .myShows: return "My Shows"
        case let .podcastShow(show): return show.name
        case .podcastEpisode: return "Now Playing"
        }
    }

    /// Screens whose first row is a text field.
    var textPrompt: String? {
        switch self {
        case .search: return "Song, artist or lyric…"
        case .mixes: return "Describe a playlist…"
        case .addFriend: return "Friend's code, like K7Q-4F2"
        case .friendName: return "Your first name…"
        case .podcastSearch: return "Show or topic…"
        default: return nil
        }
    }
}

struct Row: Identifiable {
    enum Trailing: Equatable {
        case none, chevron, score(Int), text(String), heart
        /// Still loading: a small spinner where the chevron would be.
        case spinner
        /// A song unliked from Liked Songs: still listed (tap the heart again to undo) until you leave.
        case heartOutline
    }

    let id: String
    var title: String
    var subtitle: String? = nil
    var trailing: Trailing = .none
    var isTextField = false
    /// Tapping the trailing icon (the heart on Liked Songs) does this instead of the row's action.
    var trailingAction: (() -> Void)? = nil
    /// Offered on long-press, e.g. "Remove from Liked Songs".
    var removeTitle: String? = nil
    /// What that long-press item does, when it isn't the trailing icon's action (removing a friend).
    var removeAction: (() -> Void)? = nil
    /// A friend's photo (or initial) at the start of the row.
    var avatar: FriendSnapshot? = nil
    /// An SF Symbol at the start of the row (the magnifier on Search, so it reads as a search bar).
    var icon: String? = nil
    /// What tapping the row does. Kept last so a trailing closure in `Row(...) { }` always lands here.
    var action: (() -> Void)? = nil
}

/// Where Shazam is on the Identify Song screen.
enum IdentifyState: Equatable {
    case idle
    case listening
    case matched(IdentifiedSong)
    case failed(String)
}

/// The whole app state behind the click-wheel UI: a stack of screens with one highlighted row each.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var stack: [Screen] = [.main]
    @Published private(set) var selections: [Int] = [0]
    @Published var text = "" {
        didSet { if text != oldValue { textChanged() } }
    }
    @Published var textFocused = false
    @Published private(set) var busy: String?
    @Published var toast: String?

    @Published private(set) var local: LocalState
    @Published private(set) var playlists: [PlaylistSummary] = []
    /// Songs of playlists already fetched, so Playlists' Cover Flow lists them under the cover.
    @Published private(set) var playlistDetails: [String: PlaylistDetail] = [:]
    /// The playlist made last in this session: Playlists opens on it and tags it NEW.
    @Published private(set) var newPlaylistId: String?
    /// The centre button is held on a playlist cover: a ring fills, and when it does the playlist goes.
    @Published var holdingDelete = false
    /// A playlist just deleted from Playlists: the toast offers Undo until the delete is sent.
    @Published private(set) var undoablePlaylist: PlaylistSummary?
    private var undoDetail: PlaylistDetail?
    private var undoIndex = 0
    private var deleteTask: Task<Void, Never>?
    /// How long Undo is offered before the playlist is deleted on the server.
    var undoWindow: Duration = .seconds(5)
    @Published private(set) var likes: [LikeItem] = []
    /// What the Liked Songs screen lists. Songs unliked there stay (with an empty heart) until the
    /// screen is opened again, so a mistaken tap is undone with another tap.
    @Published private(set) var likedList: [LikeItem] = []
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var health: ServerHealth?
    @Published private(set) var pendingDelete: String?
    /// The most popular music on YouTube right now, shown on Search before anything is typed.
    @Published private(set) var trending: [Pick] = []
    /// Songs for what's in the search field, scored for relevance; nothing under 50 ever arrives.
    @Published private(set) var live: SearchResponse?
    @Published private(set) var liveLoading = false
    /// Spelling help for what's typed in Search (free YouTube suggestions, asked by the phone).
    @Published private(set) var suggestions: [String] = []
    private var suggestTask: Task<Void, Never>?
    /// Set while a picked suggestion fills the field, so it doesn't ask for suggestions again.
    private var fillingSuggestion = false
    let suggester: Suggesting?
    @Published private(set) var identifyState: IdentifyState = .idle
    /// Friends added by code, with what they're playing.
    @Published private(set) var friends: [FriendSnapshot] = FriendsStore.load()
    /// Your own code and name, once the server has given them.
    @Published private(set) var friendProfile: FriendProfile?
    /// The photo friends see next to your songs, kept on the phone too.
    @Published private(set) var myPhoto: UIImage? = AvatarCache.mine
    private var photoPicker: PhotoPickerHandler?

    private var identifyTask: Task<Void, Never>?
    /// Podcasts from Apple: the top chart, search results, and each show's episodes.
    let podcastDirectory: PodcastDirectory
    let podcast: PodcastPlayer
    @Published private(set) var podcastTop: [PodcastShow] = []
    @Published private(set) var podcastResults: [PodcastShow]?
    @Published private(set) var podcastEpisodes: [Int: [PodcastEpisode]] = [:]
    @Published private(set) var followedShows: [PodcastShow] = []
    @Published private(set) var podcastLoading: String?
    private var podcastTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    let identifier: SongIdentifying
    private var liveTask: Task<Void, Never>?
    /// Asks again while an artist's song list is still being put together on the server.
    private var fillTask: Task<Void, Never>?
    var fillPause: Duration = .seconds(5)
    private var trendingTask: Task<Void, Never>?
    /// How long typing must pause before Musie asks YouTube.
    var typingPause: Duration = .milliseconds(450)
    /// Set once the wheel has bumped against the end of the list, so a long drag bumps only once.
    private var edgeBumped = false

    let api: MusieAPI
    let player: PlayerController
    /// Feeds the Home Screen widgets and friends.
    let widgetSync: WidgetSync
    /// The AI playlist curated from the song that's playing, shown under Now Playing.
    let inspired: InspiredModel
    /// Mood playlists the AI curates and every play tunes.
    let moods: MoodModel
    let settings: Settings
    private let store: LocalStore

    static let suggestedMoods = [
        "rainy night drive",
        "songs that feel like summer heartbreak",
        "sunday morning coffee",
        "90s gym energy",
        "late-night city lights",
        "feel-good road trip singalongs",
        "slow-burn soul for cooking",
        "focus without lyrics",
    ]

    init(api: MusieAPI, settings: Settings, store: LocalStore, identifier: SongIdentifying? = nil, suggester: Suggesting? = nil,
         podcasts: PodcastDirectory = ApplePodcasts(), podcastLibrary: PodcastLibrary = PodcastLibrary()) {
        self.api = api
        self.podcastDirectory = podcasts
        self.podcast = PodcastPlayer(library: podcastLibrary)
        self.followedShows = podcastLibrary.followed
        self.suggester = suggester
        self.identifier = identifier ?? ShazamIdentifier()
        self.settings = settings
        self.store = store
        let player = PlayerController(api: api, settings: settings)
        self.player = player
        self.widgetSync = WidgetSync(player: player, api: api)
        let inspired = InspiredModel(api: api, player: player, cache: InspiredCache(url: store.inspiredCacheURL))
        self.inspired = inspired
        let moods = MoodModel(api: api, player: player)
        self.moods = moods
        inspired.onQueued = { [weak moods] pick, song in moods?.learn(from: pick, title: song.title, artist: song.artist) }
        local = store.load()
        playlists = local.playlists
        player.onQueueChange = { [weak self] queue in
            guard let self else { return }
            self.local.queue = queue
            self.persist()
        }
        player.restore(local.queue)
        // One sound at a time: an episode pauses the song, and a song pauses the episode.
        podcast.onStart = { [weak player] in
            guard let player, player.state == .playing || player.state == .buffering || player.state == .loading else { return }
            player.togglePlayPause()
        }
        player.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, state == .playing || state == .loading else { return }
                if self.podcast.isPlaying { self.podcast.pause() }
            }
            .store(in: &cancellables)
        // The mood screen's rows come from the mood model.
        moods.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // Menus show whether an episode is playing; the clock ticking doesn't need to redraw them.
        podcast.$isPlaying.removeDuplicates().map { _ in () }
            .merge(with: podcast.$episode.map { $0?.id }.removeDuplicates().map { _ in () })
            .merge(with: podcast.$palette.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        WidgetCommands.handler = { [weak self] command in
            guard let self else { return }
            switch command {
            case .playPause: self.playPause()
            case .next: self.next()
            case .previous: self.previous()
            }
        }
    }

    var screen: Screen { stack.last ?? .main }
    var selection: Int { selections.last ?? 0 }
    var likedIds: Set<String> { Set(local.likedIds) }

    // MARK: Startup

    func refreshAll() async {
        async let h = try? api.health()
        async let p = try? api.playlists()
        async let l = try? api.likes()
        health = await h
        if let fetched = await p { playlists = fetched; local.playlists = fetched }
        if let fetched = await l { likes = fetched; local.likedIds = fetched.map(\.track.videoId) }
        persist()
        await refreshFriends()
    }

    // MARK: Navigation

    func push(_ screen: Screen, selecting index: Int = 0) {
        stack.append(screen)
        selections.append(index)
        edgeBumped = false
        textFocused = false
        pendingDelete = nil
        if screen.textPrompt != nil { text = "" }
        if screen == .search {
            // One click on Search and the keyboard is already up.
            live = nil
            textFocused = true
            loadTrending()
        }
    }

    /// From the title bar: jump to Now Playing, or back to it if it's already in the stack.
    func showNowPlaying() {
        guard player.current != nil, screen != .nowPlaying else { return }
        if let i = stack.lastIndex(of: .nowPlaying) {
            stack.removeSubrange((i + 1)...)
            selections.removeSubrange((i + 1)...)
            textFocused = false
        } else {
            push(.nowPlaying)
        }
    }

    func replaceTop(with screen: Screen) {
        guard stack.count > 1 else { return }
        stack[stack.count - 1] = screen
        clampSelection()
    }

    func popToRoot() {
        stack = [.main]
        selections = [0]
    }

    var canGoBack: Bool { stack.count > 1 }

    /// The MENU button: back one level. (The wheel plays the haptic on touch-down.)
    func menu() {
        textFocused = false
        edgeBumped = false
        pendingDelete = nil
        // On a screen with a text field, MENU first clears what's typed (ready for a new search);
        // a second press goes back.
        if screen.textPrompt != nil, !text.isEmpty {
            clearText()
            return
        }
        guard stack.count > 1 else { return }
        if screen == .identify { stopListening() }
        stack.removeLast()
        selections.removeLast()
        clampSelection()
    }

    /// Wipes the text field in one go and keeps the keyboard up for the next search.
    func clearText() {
        text = ""
        if screen == .podcastSearch { podcastResults = nil; podcastLoading = nil }
        selections[selections.count - 1] = 0
        textFocused = true
    }

    /// Wheel rotation. On Now Playing it scrubs; elsewhere it moves the highlight.
    func scroll(by steps: Int) {
        guard steps != 0 else { return }
        if screen == .nowPlaying {
            player.scrub(steps: steps)
            Haptics.tick()
            return
        }
        if screen == .podcastEpisode {
            podcast.scrub(steps: steps)
            Haptics.tick()
            return
        }
        let count = rows(for: screen).count
        guard count > 0 else { return }
        let old = selection
        let new = min(max(0, old + steps), count - 1)
        if new != old {
            selections[selections.count - 1] = new
            pendingDelete = nil
            edgeBumped = false
            Haptics.tick()
        } else if !edgeBumped {
            edgeBumped = true
            Haptics.edge()
        }
    }

    /// The centre button.
    func select() {
        if screen == .nowPlaying {
            if let pick = player.current { push(.scorecard(pick)) }
            return
        }
        if screen == .podcastEpisode {
            // As the centre button likes a song, it follows the show of the episode playing.
            if let show = showPlaying { toggleFollow(show) }
            return
        }
        activate(selection)
    }

    /// Moves the highlight to `index` without pressing it (a long-press on a cover, say).
    func activateSelection(_ index: Int) {
        guard rows(for: screen).indices.contains(index) else { return }
        selections[selections.count - 1] = index
    }

    func activate(_ index: Int) {
        let rows = rows(for: screen)
        guard rows.indices.contains(index) else { return }
        selections[selections.count - 1] = index
        let row = rows[index]
        if row.isTextField {
            textFocused = true
            return
        }
        row.action?()
    }

    /// The colours the whole app takes: the episode's cover while a podcast is what you're
    /// listening to, otherwise the song's.
    var bodyPalette: AlbumPalette? {
        podcastInCharge ? (podcast.palette ?? player.palette) : player.palette
    }

    /// The wheel's play, back and ahead buttons drive the episode while one is the thing you're listening to.
    var podcastInCharge: Bool {
        podcast.episode != nil && (podcast.isPlaying || screen == .podcastEpisode)
    }

    func playPause() {
        if podcastInCharge {
            podcast.togglePlayPause()
            return
        }
        if player.current == nil, let results = local.lastResults, !results.picks.isEmpty {
            play(results.picks, at: 0, mode: .relevance, query: results.query)
            return
        }
        player.togglePlayPause()
    }

    func next() {
        if podcastInCharge { podcast.skip(30); return }
        player.next()
    }

    func previous() {
        if podcastInCharge { podcast.skip(-15); return }
        player.previous()
    }

    /// ⏮ / ⏭ held down: rewind (-1) or fast-forward (+1) through the song.
    func beginScan(_ direction: Int) {
        player.beginScan(direction)
    }

    func endScan() {
        player.endScan()
    }

    func submitText() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        textFocused = false
        guard query.count >= 2 || (screen == .friendName && !query.isEmpty) else { return }
        switch screen {
        case .search:
            // Return lists the songs and highlights the first; nothing plays until one is picked.
            if let live, live.query == query, !live.picks.isEmpty {
                showSongs(live)
            } else {
                runSearch(query)
            }
        case .mixes: generateMix(mood: query)
        case .podcastSearch: searchPodcasts(query)
        case .addFriend: addFriend(code: query)
        case .friendName: setFriendName(query)
        default: break
        }
    }

    private func clampSelection() {
        let count = rows(for: screen).count
        if let last = selections.indices.last {
            selections[last] = min(selections[last], max(0, count - 1))
        }
    }

    // MARK: Rows

    func rows(for screen: Screen) -> [Row] {
        switch screen {
        case .main:
            var rows: [Row] = [
                Row(id: "search", title: "Search", icon: "magnifyingglass") { [weak self] in self?.push(.search) },
            ]
            if player.current == nil, let last = local.lastResults {
                rows.append(Row(id: "last", title: "Last Search", subtitle: last.query, trailing: .chevron) { [weak self] in self?.push(.results(last)) })
            }
            rows.append(Row(id: "mixes", title: "Playlists", trailing: .chevron) { [weak self] in self?.openPlaylists() })
            // Moods are made from your likes: with none yet there is nothing to make them from.
            if !likedIds.isEmpty {
                rows.append(Row(id: "moods", title: "Mood", subtitle: "Your likes, picked for a mood", trailing: .chevron) { [weak self] in self?.openMoods() })
            }
            rows += [
                Row(id: "liked", title: "Liked Songs", trailing: .chevron) { [weak self] in self?.openLiked() },
                Row(id: "history", title: "History", trailing: .chevron) { [weak self] in self?.openHistory() },
                Row(id: "podcasts", title: "Podcasts", subtitle: podcastsSubtitle, trailing: .chevron) { [weak self] in self?.openPodcasts() },
                Row(id: "identify", title: "Identify Song", subtitle: "Shazam what's playing around you", trailing: .chevron) { [weak self] in self?.openIdentify() },
                Row(id: "friends", title: "Friends", subtitle: friendsSubtitle, trailing: .chevron) { [weak self] in self?.openFriends() },
                Row(id: "settings", title: "Settings", trailing: .chevron) { [weak self] in self?.openSettings() },
            ]
            return rows

        case .search:
            var rows = [Row(id: "field", title: Screen.search.textPrompt!, isTextField: true)]
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed.count >= 2 {
                rows += suggestions.map { s in
                    Row(id: "suggest-\(s)", title: s, subtitle: "Suggested search", trailing: .chevron) { [weak self] in
                        self?.pickSuggestion(s)
                    }
                }
                // The search's one loading indicator: a row in the list, where the songs will appear.
                // (The strip under the title bar stays hidden on this screen.)
                let finding = Row(id: "loading", title: "Finding “\(typed)”…", trailing: .spinner)
                if let live, !(live.picks.isEmpty && (liveLoading || busy != nil)) {
                    if live.picks.isEmpty {
                        rows.append(Row(id: "none", title: "No matching songs", subtitle: "Musie only shows songs that really match"))
                    }
                    rows += live.picks.enumerated().map { i, p in
                        Row(id: "song-\(p.id)", title: p.track.title, subtitle: p.track.channel, trailing: .chevron) { [weak self] in
                            self?.playSong(in: live, at: i)
                        }
                    }
                } else {
                    rows.append(finding)
                }
                return rows
            }
            rows += local.recentSearches.prefix(3).map { q in
                Row(id: "recent-\(q)", title: q, subtitle: "Recent", trailing: .chevron) { [weak self] in self?.text = q }
            }
            if trending.isEmpty {
                rows.append(Row(id: "trending-loading", title: "Loading what's popular…"))
            }
            let popular = trending
            rows += popular.enumerated().map { i, p in
                Row(id: "trend-\(p.id)", title: p.track.title, subtitle: "Trending #\(i + 1) · \(p.track.channel)", trailing: .chevron) { [weak self] in
                    self?.play(popular, at: i, mode: .sequential, query: nil)
                }
            }
            return rows

        case let .results(r):
            var rows: [Row] = []
            if !r.picks.isEmpty {
                rows.append(Row(id: "playall", title: "Play All", subtitle: r.interpretation, trailing: .chevron) { [weak self] in
                    self?.play(r.picks, at: 0, mode: .relevance, query: r.query)
                })
                rows.append(Row(id: "save", title: "Save as Playlist", subtitle: "“\(r.playlistName)”", trailing: .chevron) { [weak self] in self?.save(r) })
            }
            if !r.interpretation.isEmpty {
                rows.append(Row(id: "more", title: "Find More Like This", trailing: .chevron) { [weak self] in self?.loadMore(r) })
            }
            rows += r.picks.enumerated().map { i, p in
                Row(id: p.id, title: p.track.title, subtitle: p.track.channel, trailing: .chevron) { [weak self] in
                    self?.play(r.picks, at: i, mode: .relevance, query: r.query)
                }
            }
            return rows

        case .nowPlaying, .podcastEpisode:
            return []

        case .moods:
            return Mood.all.map { m in
                Row(id: "mood-\(m.id)", title: m.name, subtitle: m.tagline, trailing: .chevron) { [weak self] in self?.openMood(m.id) }
            }

        case let .mood(id):
            return moodRows(id)

        case .podcasts, .podcastTop, .podcastSearch, .myShows, .podcastShow:
            return podcastRows(for: screen)

        case let .scorecard(p):
            let liked = likedIds.contains(p.id)
            var rows: [Row] = [
                Row(id: "like", title: liked ? "Liked" : "Like This Song", trailing: liked ? .heart : .none) { [weak self] in self?.toggleLike(p) },
            ]
            if player.current?.id == p.id {
                rows.append(Row(id: "youtube", title: "Continue in YouTube", subtitle: "Background play & picture-in-picture", trailing: .chevron) { [weak self] in
                    self?.continueInYouTube(p)
                })
            } else {
                rows.append(Row(id: "play", title: "Play Now", trailing: .chevron) { [weak self] in self?.play([p], at: 0, mode: .relevance, query: p.scorecard?.query) })
            }
            if let s = p.scorecard {
                rows.append(Row(id: "query", title: "“\(s.query)”", subtitle: "Found for this search"))
            }
            rows.append(Row(id: "channel", title: p.track.channel, subtitle: "YouTube channel"))
            return rows

        case .playlists:
            var rows: [Row] = [
                Row(id: "new", title: "New Playlist from a Mood", trailing: .chevron) { [weak self] in self?.push(.mixes) },
                Row(id: "auto", title: "Auto Playlist from My Likes", subtitle: "Musie builds one from what you love", trailing: .chevron) { [weak self] in self?.generateMix(mood: nil) },
            ]
            rows += playlists.map { p in
                Row(id: p.id, title: p.name, subtitle: p.id == newPlaylistId ? "Just made · \(p.trackCount) songs" : "\(p.trackCount) songs\(p.isGenerated ? " · AI playlist" : "")", trailing: .chevron) { [weak self] in self?.playPlaylist(p.id) }
            }
            return rows

        case .mixes:
            var rows = [Row(id: "field", title: Screen.mixes.textPrompt!, isTextField: true)]
            rows += Self.suggestedMoods.map { m in
                Row(id: "mix-\(m)", title: m, subtitle: "Generate this playlist", trailing: .chevron) { [weak self] in self?.generateMix(mood: m) }
            }
            return rows

        case let .playlist(p):
            var rows: [Row] = []
            if !p.items.isEmpty {
                rows.append(Row(id: "play", title: "Play All", subtitle: p.description.isEmpty ? nil : p.description, trailing: .chevron) { [weak self] in
                    self?.play(p.items, at: 0, mode: .sequential, query: nil, playlist: p.name)
                })
            }
            rows += p.items.enumerated().map { i, item in
                Row(id: item.id, title: item.track.title, subtitle: item.track.channel, trailing: .chevron) { [weak self] in
                    self?.play(p.items, at: i, mode: .sequential, query: nil, playlist: p.name)
                }
            }
            let confirming = pendingDelete == p.id
            rows.append(Row(id: "delete", title: confirming ? "Press again to delete" : "Delete Playlist") { [weak self] in self?.deletePlaylist(p) })
            return rows

        case .liked:
            if likedList.isEmpty {
                return [Row(id: "empty", title: "No liked songs yet", subtitle: "Press the centre button on Now Playing to like a song")]
            }
            let liked = likedIds
            let picks = likedList.map { Pick(track: $0.track, scorecard: nil) }
            return picks.enumerated().map { i, p in
                let isLiked = liked.contains(p.id)
                var row = Row(id: p.id, title: p.track.title, subtitle: p.track.channel, trailing: isLiked ? .heart : .heartOutline) { [weak self] in
                    self?.play(picks, at: i, mode: .sequential, query: nil, playlist: "Liked Songs")
                }
                row.trailingAction = { [weak self] in self?.toggleLike(p) }
                row.removeTitle = isLiked ? "Remove from Liked Songs" : nil
                return row
            }

        case .history:
            if history.isEmpty {
                return [Row(id: "empty", title: "Nothing played yet", subtitle: "Songs you play show up here")]
            }
            return history.map { h in
                Row(id: h.track.videoId, title: h.track.title, subtitle: h.track.channel, trailing: .chevron) { [weak self] in
                    self?.play([h.pick], at: 0, mode: .relevance, query: h.scorecard?.query)
                }
            }

        case .identify:
            return identifyRows()

        case .friends:
            return friendRows()

        case .addFriend:
            return [
                Row(id: "field", title: Screen.addFriend.textPrompt!, isTextField: true),
                Row(id: "camera", title: "Scanning a QR code?", subtitle: "Point your iPhone camera at your friend's Musie code"),
            ]

        case .friendName:
            return [
                Row(id: "field", title: Screen.friendName.textPrompt!, isTextField: true),
                Row(id: "why", title: "Shown to friends", subtitle: "Next to what you're listening to, in their widgets"),
                Row(id: "photo", title: myPhoto == nil ? "Add a Photo" : "Change Photo", subtitle: "Friends see it next to your song", trailing: .chevron) { [weak self] in
                    guard let self else { return }
                    if self.stack.contains(.profile) { self.menu() } else { self.openProfile() }
                },
            ]

        case .profile:
            return profileRows()

        case .profileCovers:
            return coverRows()

        case .settings:
            return [
                Row(id: "autoplay", title: "Auto-play Next", trailing: .text(settings.autoplay ? "On" : "Off")) { [weak self] in
                    guard let self else { return }
                    self.settings.autoplay.toggle()
                    self.objectWillChange.send()
                },
                Row(id: "threshold", title: "Minimum Score", subtitle: "Auto-play only picks songs at or above this", trailing: .text("\(settings.threshold)")) { [weak self] in
                    guard let self else { return }
                    self.settings.cycleThreshold()
                    self.objectWillChange.send()
                },
                Row(id: "video", title: "Show Video", subtitle: "Off shows the album cover instead", trailing: .text(settings.showVideo ? "On" : "Off")) { [weak self] in
                    guard let self else { return }
                    self.settings.showVideo.toggle()
                    self.objectWillChange.send()
                },
                Row(id: "haptics", title: "Wheel Haptics", trailing: .text(settings.haptics ? "On" : "Off")) { [weak self] in
                    guard let self else { return }
                    self.settings.haptics.toggle()
                    Haptics.enabled = self.settings.haptics
                    self.objectWillChange.send()
                },
                Row(id: "server", title: "Server", subtitle: health?.summary ?? "Checking…", trailing: .text("Refresh")) { [weak self] in
                    _ = Task { await self?.refreshHealth() }
                },
                // Shows whether the sideloading app kept the App Group the widgets read from.
                Row(id: "widgets", title: "Widgets",
                    subtitle: MusieShared.container != nil
                        ? "Sharing with widgets · \(MusieShared.appGroup)"
                        : "Not shared: the installer dropped the App Group (\(MusieShared.appGroup))"),
                Row(id: "clear", title: "Clear Recent Searches") { [weak self] in
                    guard let self else { return }
                    self.local.recentSearches = []
                    self.persist()
                    self.toast = "Recent searches cleared"
                },
                Row(id: "about", title: "About Musie", subtitle: "Music from YouTube · every pick scored for relevance"),
            ]
        }
    }

    // MARK: Identify Song (Shazam)

    private func identifyRows() -> [Row] {
        var rows: [Row] = []
        switch identifyState {
        case .listening:
            rows.append(Row(id: "listening", title: "Listening…", subtitle: "Hold your phone near the music · press to stop", trailing: .none) { [weak self] in
                self?.stopListening()
            })
        case let .matched(song):
            rows.append(Row(id: "play-match", title: "Play “\(song.title)”", subtitle: song.artist, trailing: .chevron) { [weak self] in
                self?.playIdentified(song)
            })
            rows.append(Row(id: "again", title: "Listen Again", trailing: .chevron) { [weak self] in self?.startListening() })
            if let url = song.appleMusicURL {
                rows.append(Row(id: "apple", title: "Open in Apple Music", trailing: .chevron) { UIApplication.shared.open(url) })
            }
        case .idle, .failed:
            rows.append(Row(id: "listen", title: "Tap to Shazam", subtitle: "Musie listens for a few seconds", trailing: .chevron) { [weak self] in
                self?.startListening()
            })
        }
        let recent = local.identified.filter { song in
            if case let .matched(current) = identifyState { return current.id != song.id }
            return true
        }
        rows += recent.map { song in
            Row(id: "found-\(song.id)", title: song.title, subtitle: "\(song.artist) · \(Self.relative(song.identifiedAt))", trailing: .chevron) { [weak self] in
                self?.playIdentified(song)
            }
        }
        return rows
    }

    private static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// Opens Identify Song and starts listening straight away: one click, like Shazam.
    func openIdentify() {
        push(.identify)
        startListening()
    }

    func startListening() {
        identifyTask?.cancel()
        // Musie's own music would drown out (or be mistaken for) the song in the room.
        if player.state == .playing { player.togglePlayPause() }
        identifyState = .listening
        selections[selections.count - 1] = 0
        player.microphoneInUse = true
        identifyTask = Task { [weak self] in
            guard let self else { return }
            defer {
                // A newer listen may have taken over; only the last one hands the audio back.
                if self.identifyState != .listening {
                    self.player.microphoneInUse = false
                    self.player.reclaimAudio()
                }
            }
            do {
                let song = try await self.identifier.identify()
                guard !Task.isCancelled else { return }
                self.local.remember(identified: song)
                self.persist()
                self.identifyState = .matched(song)
                Haptics.select()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.identifyState = .failed(message)
                self.toast = message
            }
            self.clampSelection()
        }
    }

    func stopListening() {
        guard identifyState == .listening else { return }
        identifyTask?.cancel()
        identifyTask = nil
        identifier.cancel()
        identifyState = .idle
        player.microphoneInUse = false
        player.reclaimAudio()
    }

    /// Finds the identified song's official video and plays it; the other matches follow.
    func playIdentified(_ song: IdentifiedSong) {
        perform("Finding “\(song.title)”…") { [self] in
            let result = try await api.songs(query: song.query)
            guard !result.picks.isEmpty else {
                toast = "Couldn't find “\(song.title)” on YouTube"
                return
            }
            let best = result.picks.firstIndex { AlbumMatch.overlap(song.title, $0.track.title) >= 0.6 } ?? 0
            local.lastResults = result
            persist()
            play(result.picks, at: best, mode: .relevance, query: nil)
        }
    }

    // MARK: Actions

    /// Plays a song from the playlist that's playing; the songs below it in the playlist follow.
    func playAhead(_ pick: Pick) {
        let q = player.queue
        guard let i = q.allIds.firstIndex(of: pick.id) else { return }
        player.play(q.picks, startAt: i, mode: q.mode, query: q.query, playlist: q.playlist)
    }

    func play(_ picks: [Pick], at index: Int, mode: QueueMode, query: String?, playlist: String? = nil) {
        player.play(picks, startAt: index, mode: mode, query: query, playlist: playlist)
        if screen != .nowPlaying { push(.nowPlaying) }
    }

    /// Return key with no live results yet: find the songs and list them, first one highlighted.
    /// Nothing plays until one is picked, so an artist's name never jumps straight into a song.
    func runSearch(_ query: String) {
        liveTask?.cancel()
        perform("Finding “\(query)”…") { [self] in
            let result = try await api.songs(query: query)
            live = result
            liveLoading = false
            keepFilling(result)
            if result.picks.isEmpty {
                toast = "No matching songs. Try other words."
            } else {
                showSongs(result)
            }
        }
    }

    /// An artist's name, not a song: keep their songs on screen to choose from, first one highlighted.
    /// The first time anyone looks up an artist, the server needs a minute to match all their songs
    /// to videos, and answers straight away with the ones found so far. Ask again a few times so the
    /// list fills in, keeping the highlighted song where it is.
    private func keepFilling(_ result: SearchResponse) {
        fillTask?.cancel()
        guard result.picks.count < 40, AlbumMatch.isArtistSearch(result.query, picks: result.picks) else { return }
        let query = result.query
        let pause = fillPause
        fillTask = Task { [weak self] in
            var count = result.picks.count
            var stalled = 0
            for _ in 0..<10 {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self, self.live?.query == query else { return }
                guard let more = try? await self.api.songs(query: query), !Task.isCancelled, self.live?.query == query else { continue }
                if more.picks.count > count {
                    count = more.picks.count
                    stalled = 0
                    self.replaceLive(more)
                } else {
                    stalled += 1
                    if stalled >= 2 { return }
                }
            }
        }
    }

    private func replaceLive(_ result: SearchResponse) {
        let onSearch = screen == .search
        let before = onSearch ? rows(for: .search) : []
        let selectedId = before.indices.contains(selection) ? before[selection].id : nil
        live = result
        if local.lastResults?.query == result.query {
            local.lastResults = result
            persist()
        }
        if onSearch, let selectedId, let i = rows(for: .search).firstIndex(where: { $0.id == selectedId }), let last = selections.indices.last {
            selections[last] = i
        }
        clampSelection()
    }

    /// Search results stay on screen to choose from, the first song highlighted.
    func showSongs(_ result: SearchResponse) {
        textFocused = false
        local.remember(search: result.query)
        local.lastResults = result
        persist()
        // Highlight the first song, past any suggested searches above it.
        let list = rows(for: screen)
        if let last = selections.indices.last, let first = list.firstIndex(where: { $0.id.hasPrefix("song-") }) {
            selections[last] = first
        }
    }

    /// Plays one song from search results; the rest follow by relevance.
    func playSong(in result: SearchResponse, at index: Int) {
        textFocused = false
        local.remember(search: result.query)
        local.lastResults = result
        persist()
        play(result.picks, at: index, mode: .relevance, query: nil)
    }

    /// A suggestion picked: it fills the field and searches straight away, like pressing Return.
    func pickSuggestion(_ suggestion: String) {
        suggestTask?.cancel()
        suggestions = []
        fillingSuggestion = true
        text = suggestion
        fillingSuggestion = false
        runSearch(suggestion)
    }

    private func loadSuggestions(_ query: String) {
        suggestTask?.cancel()
        guard let suggester, !fillingSuggestion, query.count >= 2 else {
            suggestions = []
            return
        }
        suggestTask = Task { [weak self] in
            // Shorter than the search pause: suggestions should keep up with typing.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = (try? await suggester.suggestions(for: query)) ?? []
            guard !Task.isCancelled, let self else { return }
            self.suggestions = found
            self.clampSelection()
        }
    }

    private func textChanged() {
        guard screen == .search else { return }
        liveTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        loadSuggestions(query)
        clampSelection()
        guard query.count >= 2 else {
            live = nil
            liveLoading = false
            return
        }
        liveLoading = true
        let pause = typingPause
        liveTask = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            do {
                let result = try await self.api.songs(query: query)
                guard !Task.isCancelled else { return }
                self.live = result
                self.liveLoading = false
                self.clampSelection()
                self.keepFilling(result)
            } catch {
                guard !Task.isCancelled else { return }
                self.liveLoading = false
                self.toast = error.localizedDescription
            }
        }
    }

    private func loadTrending() {
        guard trending.isEmpty, trendingTask == nil else { return }
        trendingTask = Task { [weak self] in
            let picks = (try? await self?.api.trending()) ?? []
            guard let self else { return }
            self.trending = picks
            self.trendingTask = nil
            self.clampSelection()
        }
    }

    /// YouTube doesn't let other apps play its videos hidden or in the background, so this hands
    /// the song to the YouTube app at the same second, where background play and picture-in-picture work.
    func continueInYouTube(_ pick: Pick) {
        let seconds = player.current?.id == pick.id ? Int(player.currentTime) : 0
        if player.state == .playing { player.togglePlayPause() }
        guard let url = URL(string: "https://www.youtube.com/watch?v=\(pick.track.videoId)&t=\(seconds)s") else { return }
        UIApplication.shared.open(url)
    }

    private func loadMore(_ r: SearchResponse) {
        perform("Finding more…") { [self] in
            let more = try await api.search(query: r.query, exclude: r.picks.map(\.id), round: 1)
            let known = Set(r.picks.map(\.id))
            let merged = (r.picks + more.picks.filter { !known.contains($0.id) }).sorted { ($0.score ?? 0) > ($1.score ?? 0) }
            let updated = SearchResponse(query: r.query, interpretation: r.interpretation, playlistName: r.playlistName, moodTags: r.moodTags, picks: merged)
            local.lastResults = updated
            persist()
            replaceTop(with: .results(updated))
            toast = "Added \(merged.count - r.picks.count) songs"
        }
    }

    private func save(_ r: SearchResponse) {
        let picks = r.picks.filter { ($0.score ?? 0) >= settings.threshold }
        perform("Saving playlist…") { [self] in
            let saved = try await api.createPlaylist(name: r.playlistName, mood: r.query, description: r.interpretation, picks: picks.isEmpty ? Array(r.picks.prefix(10)) : picks)
            upsert(saved.summary)
            toast = "Saved “\(saved.name)” (\(saved.trackCount) songs)"
        }
    }

    func generateMix(mood: String?) {
        perform(mood == nil ? "Mixing from your likes…" : "Building your playlist…") { [self] in
            let mix = try await api.generatePlaylist(mood: mood)
            upsert(mix.summary)
            playlistDetails[mix.id] = mix
            newPlaylistId = mix.id
            if case .mixes = screen { menu() }
            // Back on Playlists, the new one is the cover in the middle.
            if let i = stack.lastIndex(of: .playlists) { selections[i] = Self.playlistActions }
            // No song list screen in between: the new playlist starts playing.
            startPlaylist(mix)
        }
    }

    /// Playlists' first covers make a playlist (from a mood, from likes); the playlists follow.
    static let playlistActions = 2

    private func openPlaylists() {
        // Cover Flow opens on the newest playlist; with none yet, on making one.
        push(.playlists, selecting: playlists.isEmpty ? 0 : Self.playlistActions)
        Task {
            if let fetched = try? await api.playlists() {
                playlists = fetched
                local.playlists = fetched
                persist()
                clampSelection()
            }
        }
    }

    /// The playlist whose cover is in the middle of Playlists, if it is one.
    var centredPlaylist: PlaylistSummary? {
        let i = selection - Self.playlistActions
        return screen == .playlists && playlists.indices.contains(i) ? playlists[i] : nil
    }

    /// Fetches a playlist's songs for the Cover Flow, once.
    func loadPlaylistDetail(_ id: String) async {
        guard playlistDetails[id] == nil, let detail = try? await api.playlist(id: id) else { return }
        playlistDetails[id] = detail
    }

    /// Hold-to-delete on Playlists: the centre playlist leaves the Cover Flow at once, and the server
    /// delete waits a few seconds so Undo can bring it back.
    func deleteCentredPlaylist() {
        holdingDelete = false
        guard let p = centredPlaylist, let i = playlists.firstIndex(of: p) else { return }
        finishPendingDelete()
        Haptics.press()
        undoablePlaylist = p
        undoDetail = playlistDetails[p.id]
        undoIndex = i
        playlists.remove(at: i)
        playlistDetails[p.id] = nil
        if newPlaylistId == p.id { newPlaylistId = nil }
        local.playlists = playlists
        persist()
        clampSelection()
        toast = "Deleted “\(p.name)”"
        let wait = undoWindow
        deleteTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.sendPendingDelete()
        }
    }

    /// Undo on the toast: the playlist comes back where it was.
    func undoDelete() {
        guard let p = undoablePlaylist else { return }
        deleteTask?.cancel()
        deleteTask = nil
        undoablePlaylist = nil
        playlists.insert(p, at: min(undoIndex, playlists.count))
        if let d = undoDetail { playlistDetails[p.id] = d }
        undoDetail = nil
        local.playlists = playlists
        persist()
        if screen == .playlists, let last = selections.indices.last {
            selections[last] = min(undoIndex, playlists.count - 1) + Self.playlistActions
        }
        toast = nil
    }

    /// Sends a delete still waiting on Undo now (a second delete doesn't wait for the first).
    private func finishPendingDelete() {
        deleteTask?.cancel()
        deleteTask = nil
        sendPendingDelete()
    }

    private func sendPendingDelete() {
        guard let p = undoablePlaylist else { return }
        let index = undoIndex
        undoablePlaylist = nil
        undoDetail = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.deletePlaylist(id: p.id)
            } catch {
                // The server still has it: put it back rather than lose track of it.
                self.playlists.insert(p, at: min(index, self.playlists.count))
                self.local.playlists = self.playlists
                self.persist()
                self.toast = "Couldn't delete “\(p.name)”"
            }
        }
    }

    /// The centre button on a playlist cover: play it from the first song, straight to Now Playing.
    func playPlaylist(_ id: String) {
        if let known = playlistDetails[id] {
            startPlaylist(known)
            return
        }
        perform("Starting playlist…") { [self] in
            let detail = try await api.playlist(id: id)
            playlistDetails[id] = detail
            startPlaylist(detail)
        }
    }

    private func startPlaylist(_ p: PlaylistDetail) {
        guard !p.items.isEmpty else {
            toast = "“\(p.name)” has no songs"
            return
        }
        // Plays, skips and likes in an AI playlist teach the next one.
        if p.isGenerated {
            for pick in p.items { moods.learn(from: pick, title: pick.track.title, artist: pick.track.channel) }
        }
        play(p.items, at: 0, mode: .sequential, query: nil, playlist: p.name)
    }


    private func deletePlaylist(_ p: PlaylistDetail) {
        guard pendingDelete == p.id else {
            pendingDelete = p.id
            return
        }
        perform("Deleting…") { [self] in
            try await api.deletePlaylist(id: p.id)
            playlists.removeAll { $0.id == p.id }
            playlistDetails[p.id] = nil
            if newPlaylistId == p.id { newPlaylistId = nil }
            local.playlists = playlists
            persist()
            menu()
            toast = "Deleted “\(p.name)”"
        }
    }

    func openLiked() {
        likedList = likes
        push(.liked)
        Task {
            if let fetched = try? await api.likes() {
                likes = fetched
                likedList = fetched
                local.likedIds = fetched.map(\.track.videoId)
                persist()
            }
        }
    }

    private func openHistory() {
        push(.history)
        Task {
            if let fetched = try? await api.history() { history = fetched }
        }
    }

    private func openSettings() {
        push(.settings)
        Task { await refreshHealth() }
    }

    private func refreshHealth() async {
        do {
            health = try await api.health()
        } catch {
            toast = error.localizedDescription
        }
    }

    /// How long an unliked song stays in Liked Songs (heart empty, row dimmed, a tap brings it back)
    /// before it fades away.
    var unlikeFadeDelay: Duration = .milliseconds(1200)

    private func fadeOutUnliked(_ id: String) {
        Task { [weak self] in
            guard let delay = self?.unlikeFadeDelay else { return }
            try? await Task.sleep(for: delay)
            guard let self, !self.likedIds.contains(id) else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                self.likedList.removeAll { $0.track.videoId == id }
                self.clampSelection()
            }
        }
    }

    // MARK: Podcasts

    private var podcastsSubtitle: String? {
        if let e = podcast.episode, podcast.isPlaying { return "Playing · \(e.showName)" }
        return "Top shows from Apple Podcasts"
    }

    func openPodcasts() {
        push(.podcasts)
        loadTopShows()
    }

    private func loadTopShows() {
        guard podcastTop.isEmpty else { return }
        Task {
            if let shows = try? await podcastDirectory.topShows() {
                podcastTop = shows
                clampSelection()
            }
        }
    }

    func openShow(_ show: PodcastShow) {
        push(.podcastShow(show))
        guard podcastEpisodes[show.id] == nil else { return }
        Task {
            do {
                podcastEpisodes[show.id] = try await podcastDirectory.episodes(of: show)
            } catch {
                podcastEpisodes[show.id] = []
                toast = "Couldn't load episodes"
            }
            clampSelection()
        }
    }

    func searchPodcasts(_ term: String) {
        podcastTask?.cancel()
        podcastResults = nil
        podcastLoading = term
        podcastTask = Task { [weak self] in
            guard let self else { return }
            let found = (try? await self.podcastDirectory.search(term)) ?? []
            guard !Task.isCancelled else { return }
            self.podcastResults = found
            self.podcastLoading = nil
            self.clampSelection()
        }
    }

    func isFollowing(_ show: PodcastShow) -> Bool { followedShows.contains { $0.id == show.id } }

    /// The show of the episode playing: its full entry when Musie has seen it in a list, else one
    /// made from the episode.
    var showPlaying: PodcastShow? {
        guard let e = podcast.episode else { return nil }
        let known = (followedShows + podcastTop + (podcastResults ?? [])).first { $0.id == e.showId }
        return known ?? PodcastShow(id: e.showId, name: e.showName, artist: e.showName, artworkURL: e.artworkURL, genre: nil)
    }

    /// True when the show of the episode playing is in My Shows.
    var followingShowPlaying: Bool {
        guard let id = podcast.episode?.showId else { return false }
        return followedShows.contains { $0.id == id }
    }

    func toggleFollow(_ show: PodcastShow) {
        if isFollowing(show) {
            followedShows.removeAll { $0.id == show.id }
            toast = "Unfollowed"
        } else {
            followedShows.insert(show, at: 0)
            toast = "Following \(show.name)"
        }
        podcast.library.followed = followedShows
        Haptics.press()
    }

    func playEpisode(_ episode: PodcastEpisode) {
        podcast.play(episode)
        push(.podcastEpisode)
    }

    private func showRow(_ show: PodcastShow, subtitle: String? = nil) -> Row {
        Row(id: "show-\(show.id)", title: show.name, subtitle: subtitle ?? show.artist, trailing: .chevron) { [weak self] in
            self?.openShow(show)
        }
    }

    private func podcastRows(for screen: Screen) -> [Row] {
        switch screen {
        case .podcasts:
            var rows: [Row] = []
            if let e = podcast.episode {
                rows.append(Row(id: "pod-now", title: podcast.isPlaying ? "Now Playing" : "Continue Listening", subtitle: e.title, trailing: .chevron) { [weak self] in
                    guard let self else { return }
                    if !self.podcast.isPlaying { self.podcast.resume() }
                    self.push(.podcastEpisode)
                })
            }
            rows += [
                Row(id: "pod-top", title: "Top Shows", subtitle: podcastTop.first.map { "#1 · \($0.name)" } ?? "Today's Apple Podcasts chart", trailing: .chevron) { [weak self] in
                    self?.push(.podcastTop)
                },
                Row(id: "pod-mine", title: "My Shows", subtitle: followedShows.isEmpty ? "Follow a show to keep it here" : nil,
                    trailing: followedShows.isEmpty ? .chevron : .text("\(followedShows.count)")) { [weak self] in
                    self?.push(.myShows)
                },
                Row(id: "pod-search", title: "Search Podcasts", trailing: .chevron) { [weak self] in self?.push(.podcastSearch) },
            ]
            return rows

        case .podcastTop:
            if podcastTop.isEmpty { return [Row(id: "pod-loading", title: "Loading the chart…")] }
            return podcastTop.enumerated().map { i, show in
                showRow(show, subtitle: ["#\(i + 1)", show.artist].filter { !$0.isEmpty }.joined(separator: " · "))
            }

        case .myShows:
            if followedShows.isEmpty {
                return [Row(id: "pod-none", title: "No shows yet", subtitle: "Press the centre button on an episode to follow")]
            }
            return followedShows.map { showRow($0) }

        case .podcastSearch:
            var rows = [Row(id: "field", title: Screen.podcastSearch.textPrompt!, isTextField: true)]
            if let term = podcastLoading {
                rows.append(Row(id: "pod-searching", title: "Searching for “\(term)”…"))
            } else if let found = podcastResults {
                if found.isEmpty { rows.append(Row(id: "pod-empty", title: "No shows found")) }
                rows += found.map { showRow($0) }
            } else {
                rows += podcastTop.prefix(5).map { showRow($0, subtitle: "Popular · \($0.artist)") }
            }
            return rows

        case let .podcastShow(show):
            let following = isFollowing(show)
            var rows = [Row(id: "follow", title: following ? "Following" : "Follow", subtitle: following ? "In My Shows" : "Keep this show in My Shows",
                            trailing: following ? .heart : .none) { [weak self] in self?.toggleFollow(show) }]
            guard let episodes = podcastEpisodes[show.id] else {
                rows.append(Row(id: "ep-loading", title: "Loading episodes…"))
                return rows
            }
            if episodes.isEmpty { rows.append(Row(id: "ep-none", title: "No episodes to play")) }
            rows += episodes.map { e in
                let line = [PodcastFormat.episodeLine(e), podcast.library.progressText(e)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                let playing = podcast.episode?.id == e.id && podcast.isPlaying
                return Row(id: "ep-\(e.id)", title: e.title, subtitle: line, trailing: playing ? .text("▶︎") : .chevron) { [weak self] in
                    self?.playEpisode(e)
                }
            }
            return rows

        default:
            return []
        }
    }

    // MARK: Friends

    private var friendsSubtitle: String? {
        let live = friends.filter(\.live)
        if let first = live.first {
            return live.count == 1 ? "\(first.displayName) is listening now" : "\(live.count) friends listening now"
        }
        return friends.isEmpty ? "Share a code, see what they play" : nil
    }

    private func friendRows() -> [Row] {
        var rows: [Row] = [
            // Your code and QR sit above these rows on the Friends screen itself.
            Row(id: "share", title: "Share Code", subtitle: "Send it in Messages or anywhere", trailing: .chevron) { [weak self] in
                self?.shareCode()
            },
            Row(id: "profile", title: "Music Profile", subtitle: profileSubtitle, trailing: .chevron) { [weak self] in
                self?.openProfile()
            },
            Row(id: "add", title: "Add a Friend", subtitle: "Type their code or scan their QR", trailing: .chevron) { [weak self] in
                self?.push(.addFriend)
            },
        ]
        let sorted = friends.sorted { a, b in
            if a.live != b.live { return a.live }
            return (a.updatedAt ?? 0) > (b.updatedAt ?? 0)
        }
        rows += sorted.map { friend in
            var row = Row(id: "friend-\(friend.id)",
                          title: friend.displayName,
                          subtitle: Self.friendLine(friend),
                          trailing: friend.nowPlaying == nil ? .none : .chevron) { [weak self] in
                self?.playFriend(friend)
            }
            row.avatar = friend
            row.removeTitle = "Remove Friend"
            row.removeAction = { [weak self] in self?.removeFriend(friend) }
            return row
        }
        return rows
    }

    static func friendLine(_ friend: FriendSnapshot) -> String {
        guard let song = friend.nowPlaying else { return "Nothing played yet" }
        let what = song.artist.isEmpty ? song.title : "\(song.title) · \(song.artist)"
        if friend.live { return "Listening now · \(what)" }
        if let date = friend.updatedDate { return "\(what) · \(relative(date))" }
        return what
    }

    func openFriends() {
        push(.friends)
        Task {
            await refreshFriends()
            if friendProfile == nil { friendProfile = try? await api.friendProfile() }
        }
    }

    func refreshFriends() async {
        guard let fetched = try? await api.friends() else { return }
        let newPhotos = await AvatarCache.fetch(fetched)
        if fetched != friends || newPhotos {
            friends = fetched
            FriendsStore.save(fetched)
            WidgetSync.reloadFriends()
        }
    }

    func addFriend(code: String) {
        guard FriendCode.isComplete(code) else {
            toast = "Codes are six letters and numbers"
            return
        }
        if let mine = friendProfile?.code, FriendCode.normalize(mine) == FriendCode.normalize(code) {
            toast = "That's your own code"
            return
        }
        perform("Adding your friend…") { [self] in
            let friend = try await api.addFriend(code: code)
            friends.removeAll { $0.id == friend.id }
            friends.insert(friend, at: 0)
            FriendsStore.save(friends)
            WidgetSync.reloadFriends()
            toast = "\(friend.displayName) added"
            Task { [weak self] in
                if await AvatarCache.fetch([friend]) {
                    self?.objectWillChange.send()
                    WidgetSync.reloadFriends()
                }
            }
            text = ""
            if screen == .addFriend { menu() }
            if screen != .friends { push(.friends) }
        }
    }

    func setFriendName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        perform("Saving…") { [self] in
            friendProfile = try await api.setFriendName(String(trimmed.prefix(24)))
            toast = "Friends will see \(trimmed)"
            if screen == .friendName { menu() }
        }
    }

    // MARK: Music Profile

    private var profileSubtitle: String {
        if myPhoto == nil { return "Add a photo friends see with your songs" }
        return friendProfile?.name.map { "Photo · \($0)" } ?? "Photo and name friends see"
    }

    func openProfile() {
        push(.profile)
        guard friendProfile == nil else { return }
        Task { friendProfile = try? await api.friendProfile() }
    }

    /// Covers from Liked Songs, one per album art.
    var coverChoices: [Track] {
        var seen = Set<String>()
        return (likedList.isEmpty ? likes : likedList).map(\.track).filter { track in
            guard let url = track.thumbnailUrl, !url.isEmpty else { return false }
            return seen.insert(url).inserted
        }.prefix(40).map { $0 }
    }

    private func profileRows() -> [Row] {
        var rows: [Row] = [
            Row(id: "choose", title: "Choose Photo", subtitle: "From your photo library", trailing: .chevron) { [weak self] in
                self?.pickPhoto(camera: false)
            },
        ]
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            rows.append(Row(id: "take", title: "Take Photo", subtitle: "Use the camera", trailing: .chevron) { [weak self] in
                self?.pickPhoto(camera: true)
            })
        }
        rows.append(Row(id: "cover", title: "Wear a Cover", subtitle: "A cover from your Liked Songs", trailing: .chevron) { [weak self] in
            self?.openCovers()
        })
        rows.append(Row(id: "name", title: "Your Name", subtitle: friendProfile?.name ?? "Friends see this with your songs", trailing: .chevron) { [weak self] in
            self?.push(.friendName)
        })
        if myPhoto != nil {
            rows.append(Row(id: "remove", title: "Remove Photo", subtitle: "Friends see your initial instead") { [weak self] in
                self?.setPhoto(nil)
            })
        }
        return rows
    }

    private func coverRows() -> [Row] {
        let covers = coverChoices
        guard !covers.isEmpty else {
            return [Row(id: "none", title: "No covers yet", subtitle: "Like a song and its cover shows up here")]
        }
        return covers.map { track in
            Row(id: "cover-\(track.videoId)", title: track.title, subtitle: track.channel, trailing: .chevron) { [weak self] in
                self?.wearCover(track)
            }
        }
    }

    private func openCovers() {
        if likedList.isEmpty { likedList = likes }
        push(.profileCovers)
        Task {
            if let fetched = try? await api.likes() {
                likes = fetched
                likedList = fetched
            }
        }
    }

    private func pickPhoto(camera: Bool) {
        let picker = UIImagePickerController()
        picker.sourceType = camera ? .camera : .photoLibrary
        if camera { picker.cameraDevice = .front }
        picker.allowsEditing = true
        let handler = PhotoPickerHandler { [weak self] image in
            self?.photoPicker = nil
            if let image { self?.setPhoto(image) }
        }
        photoPicker = handler
        picker.delegate = handler
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        var top = root
        while let presented = top?.presentedViewController { top = presented }
        top?.present(picker, animated: true)
    }

    private func wearCover(_ track: Track) {
        guard let url = track.thumbnailUrl.flatMap(URL.init(string:)) else { return }
        busy = "Getting the cover…"
        Task {
            let data = await ArtworkCache.download(url, maxPixels: 600)
            busy = nil
            guard let data, let image = UIImage(data: data) else {
                toast = "Couldn't get that cover"
                return
            }
            setPhoto(image)
        }
    }

    /// Saves the photo on the phone and sends it to the server, so friends see it; nil removes it.
    func setPhoto(_ image: UIImage?) {
        let jpeg = image.flatMap(AvatarCache.squareJPEG)
        if image != nil, jpeg == nil {
            toast = "That photo couldn't be used"
            return
        }
        let previous = myPhoto
        myPhoto = jpeg.flatMap(UIImage.init(data:))
        AvatarCache.saveMine(jpeg)
        perform(jpeg == nil ? "Removing photo…" : "Saving photo…") { [self] in
            do {
                friendProfile = try await api.setAvatar(jpeg)
                toast = jpeg == nil ? "Photo removed" : "Friends will see your photo"
                if screen == .profileCovers { menu() }
            } catch {
                myPhoto = previous
                AvatarCache.saveMine(previous.flatMap(AvatarCache.squareJPEG))
                throw error
            }
        }
    }

    /// From the row's long-press menu, which is the confirmation.
    func removeFriend(_ friend: FriendSnapshot) {
        friends.removeAll { $0.id == friend.id }
        FriendsStore.save(friends)
        WidgetSync.reloadFriends()
        toast = "\(friend.displayName) removed"
        Task { try? await api.removeFriend(id: friend.id) }
    }

    func playFriend(_ friend: FriendSnapshot) {
        guard let song = friend.nowPlaying else {
            toast = "\(friend.displayName) hasn't played anything yet"
            return
        }
        playShared(videoId: song.videoId, title: song.title, artist: song.artist, artwork: song.artworkUrl, duration: song.duration)
    }

    private func playShared(videoId: String, title: String, artist: String, artwork: String?, duration: Double?) {
        let track = Track(videoId: videoId, title: title.isEmpty ? "Song" : title, channel: artist, thumbnailUrl: artwork,
                          durationSeconds: duration.map { Int($0) })
        play([Pick(track: track, scorecard: nil)], at: 0, mode: .sequential, query: nil)
    }

    /// Text for the share sheet: the code and a link that adds you in one tap.
    var shareText: String? {
        guard let code = friendProfile?.code else { return nil }
        return "Add me on Musie: \(FriendCode.display(code))\n\(MusieLink.add(code: code).url.absoluteString)"
    }

    private func shareCode() {
        guard let text = shareText else {
            toast = "Still getting your code…"
            return
        }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        var top = root
        while let presented = top?.presentedViewController { top = presented }
        top?.present(sheet, animated: true)
    }

    /// musie:// links from the widgets and from friends' QR codes.
    func handle(_ link: MusieLink) {
        switch link {
        case .open:
            break
        case .friends:
            popToRoot()
            openFriends()
        case let .add(code):
            popToRoot()
            push(.friends)
            Task {
                if friendProfile == nil { friendProfile = try? await api.friendProfile() }
                addFriend(code: code)
            }
        case let .play(videoId, title, artist, artwork):
            playShared(videoId: videoId, title: title, artist: artist, artwork: artwork, duration: nil)
        }
    }

    // MARK: Moods

    func openMoods() {
        // Lands on the mood last opened, so coming back feels like the wheel never moved.
        let i = moods.moodId.flatMap { id in Mood.all.firstIndex { $0.id == id } } ?? 0
        push(.moods, selecting: i)
    }

    func openMood(_ id: String) {
        moods.open(id)
        push(.mood(id))
    }

    func moodRows(_ id: String) -> [Row] {
        guard moods.moodId == id else { return [] }
        var rows: [Row] = []
        if let list = moods.playlist, !list.songs.isEmpty {
            rows.append(Row(id: "mood-play", title: "Play \(list.name)", subtitle: moodTuning(list), trailing: .chevron) { [weak self] in
                self?.moods.playAll()
            })
            rows.append(Row(id: "mood-fresh", title: "Fresh Picks", subtitle: "New songs for this mood", trailing: .chevron) { [weak self] in
                self?.moods.freshPicks()
            })
            if let failed = moods.failed {
                rows.append(Row(id: "mood-failed", title: failed))
            }
            for (i, song) in list.songs.enumerated() where !moods.unavailable.contains(i) {
                let playing = moods.playingIndex == i
                let starting = moods.starting == i
                let subtitle = starting ? "Finding the official video…" : (playing ? "Playing · \(song.artist)" : song.artist)
                rows.append(Row(id: "mood-song-\(song.id)", title: song.title, subtitle: subtitle, trailing: playing ? .text("♪") : .none) { [weak self] in
                    self?.moods.play(at: i)
                })
            }
        } else if moods.loading {
            rows.append(Row(id: "mood-loading", title: "Curating your \(Mood.named(id)?.name ?? "mood") playlist…", subtitle: "The AI is picking songs"))
        } else if let failed = moods.failed {
            rows.append(Row(id: "mood-retry", title: "Try Again", subtitle: failed, trailing: .chevron) { [weak self] in self?.moods.open(id) })
        }
        return rows
    }

    private func moodTuning(_ list: MoodPlaylist) -> String {
        let n = list.tunedBy ?? 0
        return n == 0 ? "\(list.songs.count) songs · plays tune it to you" : "\(list.songs.count) songs · tuned by \(n) of your plays"
    }

    func toggleLike(_ pick: Pick) {
        let liked = !likedIds.contains(pick.id)
        if liked { moods.liked(pick) }
        if liked {
            local.likedIds.append(pick.id)
            likes.insert(LikeItem(likedAt: ISO8601DateFormatter().string(from: Date()), track: pick.track), at: 0)
        } else {
            local.likedIds.removeAll { $0 == pick.id }
            likes.removeAll { $0.track.videoId == pick.id }
        }
        persist()
        toast = liked ? "Added to Liked Songs" : "Removed from Liked Songs"
        if !liked, likedList.contains(where: { $0.track.videoId == pick.id }) { fadeOutUnliked(pick.id) }
        Task {
            do {
                try await api.setLiked(liked, videoId: pick.id)
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    private func upsert(_ summary: PlaylistSummary) {
        playlists.removeAll { $0.id == summary.id }
        playlists.insert(summary, at: 0)
        local.playlists = playlists
        persist()
    }

    /// True on Search once something is typed: its list then shows the one loading row
    /// ("Finding “…”…"), so the strip under the title bar would only repeat it.
    var loadingShownInList: Bool {
        screen == .search && text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    private func perform(_ message: String, _ work: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        busy = message
        Task {
            defer { busy = nil }
            do {
                try await work()
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    private func persist() {
        store.save(local)
        LikedSongs.save(local.likedIds)
    }
}

/// Hands the chosen (and squared-up) photo back from the system picker.
@MainActor
final class PhotoPickerHandler: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let done: @MainActor (UIImage?) -> Void
    init(done: @escaping @MainActor (UIImage?) -> Void) { self.done = done }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
        picker.dismiss(animated: true)
        done(image)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        done(nil)
    }
}
