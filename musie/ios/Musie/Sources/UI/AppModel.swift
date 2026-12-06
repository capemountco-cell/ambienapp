import Foundation
import SwiftUI

/// Every place the click wheel can take you.
enum Screen: Hashable {
    case main
    case search
    case results(SearchResponse)
    case nowPlaying
    case scorecard(Pick)
    case playlists
    case mixes
    case playlist(PlaylistDetail)
    case liked
    case history
    case settings

    var title: String {
        switch self {
        case .main: return "Musie"
        case .search: return "Mood Search"
        case let .results(r): return r.playlistName
        case .nowPlaying: return "Now Playing"
        case .scorecard: return "Scorecard"
        case .playlists: return "Musie Mixes"
        case .mixes: return "New Mix"
        case let .playlist(p): return p.name
        case .liked: return "Liked Songs"
        case .history: return "History"
        case .settings: return "Settings"
        }
    }

    /// Screens whose first row is a text field.
    var textPrompt: String? {
        switch self {
        case .search: return "Type a mood, scene or song…"
        case .mixes: return "Describe a mix…"
        default: return nil
        }
    }
}

struct Row: Identifiable {
    enum Trailing: Equatable {
        case none, chevron, score(Int), text(String), heart
    }

    let id: String
    var title: String
    var subtitle: String? = nil
    var trailing: Trailing = .none
    var isTextField = false
    var action: (() -> Void)? = nil
}

/// The whole app state behind the click-wheel UI: a stack of screens with one highlighted row each.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var stack: [Screen] = [.main]
    @Published private(set) var selections: [Int] = [0]
    @Published var text = ""
    @Published var textFocused = false
    @Published private(set) var busy: String?
    @Published var toast: String?

    @Published private(set) var local: LocalState
    @Published private(set) var playlists: [PlaylistSummary] = []
    @Published private(set) var likes: [LikeItem] = []
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var health: ServerHealth?
    @Published private(set) var pendingDelete: String?
    /// Set once the wheel has bumped against the end of the list, so a long drag bumps only once.
    private var edgeBumped = false

    let api: MusieAPI
    let player: PlayerController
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

    init(api: MusieAPI, settings: Settings, store: LocalStore) {
        self.api = api
        self.settings = settings
        self.store = store
        self.player = PlayerController(api: api, settings: settings)
        local = store.load()
        playlists = local.playlists
        player.onQueueChange = { [weak self] queue in
            guard let self else { return }
            self.local.queue = queue
            self.persist()
        }
        player.restore(local.queue)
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
    }

    // MARK: Navigation

    func push(_ screen: Screen, selecting index: Int = 0) {
        stack.append(screen)
        selections.append(index)
        edgeBumped = false
        textFocused = false
        pendingDelete = nil
        if screen.textPrompt != nil { text = "" }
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
        guard stack.count > 1 else { return }
        stack.removeLast()
        selections.removeLast()
        clampSelection()
    }

    /// Wheel rotation. On Now Playing it scrubs; elsewhere it moves the highlight.
    func scroll(by steps: Int) {
        guard steps != 0 else { return }
        if screen == .nowPlaying {
            player.seek(by: Double(steps) * 5)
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
        activate(selection)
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

    func playPause() {
        if player.current == nil, let results = local.lastResults, !results.picks.isEmpty {
            play(results.picks, at: 0, mode: .relevance, query: results.query)
            return
        }
        player.togglePlayPause()
    }

    func next() {
        player.next()
    }

    func previous() {
        player.previous()
    }

    func submitText() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        textFocused = false
        guard query.count >= 2 else { return }
        switch screen {
        case .search: runSearch(query)
        case .mixes: generateMix(mood: query)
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
            var rows: [Row] = [Row(id: "search", title: "Mood Search", trailing: .chevron) { [weak self] in self?.push(.search) }]
            if player.current != nil {
                rows.append(Row(id: "now", title: "Now Playing", trailing: .chevron) { [weak self] in self?.push(.nowPlaying) })
            } else if let last = local.lastResults {
                rows.append(Row(id: "last", title: "Last Search", subtitle: last.query, trailing: .chevron) { [weak self] in self?.push(.results(last)) })
            }
            rows += [
                Row(id: "mixes", title: "Musie Mixes", trailing: .chevron) { [weak self] in self?.openPlaylists() },
                Row(id: "liked", title: "Liked Songs", trailing: .chevron) { [weak self] in self?.openLiked() },
                Row(id: "history", title: "History", trailing: .chevron) { [weak self] in self?.openHistory() },
                Row(id: "settings", title: "Settings", trailing: .chevron) { [weak self] in self?.openSettings() },
            ]
            return rows

        case .search:
            var rows = [Row(id: "field", title: Screen.search.textPrompt!, isTextField: true)]
            rows += local.recentSearches.map { q in
                Row(id: "recent-\(q)", title: q, subtitle: "Recent", trailing: .chevron) { [weak self] in self?.runSearch(q) }
            }
            rows += Self.suggestedMoods.filter { m in !local.recentSearches.contains { $0.caseInsensitiveCompare(m) == .orderedSame } }.map { m in
                Row(id: "mood-\(m)", title: m, subtitle: "Try this mood", trailing: .chevron) { [weak self] in self?.runSearch(m) }
            }
            return rows

        case let .results(r):
            var rows: [Row] = []
            if !r.picks.isEmpty {
                rows.append(Row(id: "playall", title: "Play by Relevance", subtitle: r.interpretation, trailing: .chevron) { [weak self] in
                    self?.play(r.picks, at: 0, mode: .relevance, query: r.query)
                })
                rows.append(Row(id: "save", title: "Save as Mix", subtitle: "“\(r.playlistName)”", trailing: .chevron) { [weak self] in self?.save(r) })
            }
            rows.append(Row(id: "more", title: "Find More Like This", trailing: .chevron) { [weak self] in self?.loadMore(r) })
            rows += r.picks.enumerated().map { i, p in
                Row(id: p.id, title: p.track.title, subtitle: p.scorecard?.reasons.first ?? p.track.channel, trailing: .score(p.score ?? 0)) { [weak self] in
                    self?.play(r.picks, at: i, mode: .relevance, query: r.query)
                }
            }
            return rows

        case .nowPlaying:
            return []

        case let .scorecard(p):
            let liked = likedIds.contains(p.id)
            var rows: [Row] = [
                Row(id: "like", title: liked ? "Liked" : "Like This Song", trailing: liked ? .heart : .none) { [weak self] in self?.toggleLike(p) },
            ]
            if player.current?.id != p.id {
                rows.append(Row(id: "play", title: "Play Now", trailing: .chevron) { [weak self] in self?.play([p], at: 0, mode: .relevance, query: p.scorecard?.query) })
            }
            if let s = p.scorecard {
                rows += s.reasons.enumerated().map { i, reason in Row(id: "reason-\(i)", title: reason, subtitle: "Why it fits") }
                if !s.tags.isEmpty { rows.append(Row(id: "tags", title: s.tags.map { "#\($0)" }.joined(separator: " "), subtitle: "Mood tags")) }
                rows.append(Row(id: "query", title: "“\(s.query)”", subtitle: "Scored for this search"))
            } else {
                rows.append(Row(id: "noscore", title: "No AI scorecard", subtitle: "Played from a list, not a mood search"))
            }
            rows.append(Row(id: "channel", title: p.track.channel, subtitle: "YouTube channel"))
            return rows

        case .playlists:
            var rows: [Row] = [
                Row(id: "new", title: "New Mix from a Mood", trailing: .chevron) { [weak self] in self?.push(.mixes) },
                Row(id: "auto", title: "Auto Mix from My Likes", subtitle: "Musie builds one from what you love", trailing: .chevron) { [weak self] in self?.generateMix(mood: nil) },
            ]
            rows += playlists.map { p in
                Row(id: p.id, title: p.name, subtitle: "\(p.trackCount) songs\(p.isGenerated ? " · AI mix" : "")", trailing: .chevron) { [weak self] in self?.openPlaylist(p.id) }
            }
            return rows

        case .mixes:
            var rows = [Row(id: "field", title: Screen.mixes.textPrompt!, isTextField: true)]
            rows += Self.suggestedMoods.map { m in
                Row(id: "mix-\(m)", title: m, subtitle: "Generate this mix", trailing: .chevron) { [weak self] in self?.generateMix(mood: m) }
            }
            return rows

        case let .playlist(p):
            var rows: [Row] = []
            if !p.items.isEmpty {
                rows.append(Row(id: "play", title: "Play Mix", subtitle: p.description.isEmpty ? nil : p.description, trailing: .chevron) { [weak self] in
                    self?.play(p.items, at: 0, mode: .sequential, query: nil)
                })
            }
            rows += p.items.enumerated().map { i, item in
                Row(id: item.id, title: item.track.title, subtitle: item.track.channel, trailing: item.score.map { Row.Trailing.score($0) } ?? Row.Trailing.none) { [weak self] in
                    self?.play(p.items, at: i, mode: .sequential, query: nil)
                }
            }
            let confirming = pendingDelete == p.id
            rows.append(Row(id: "delete", title: confirming ? "Press again to delete" : "Delete Mix") { [weak self] in self?.deletePlaylist(p) })
            return rows

        case .liked:
            if likes.isEmpty {
                return [Row(id: "empty", title: "No liked songs yet", subtitle: "Open a scorecard on Now Playing to like a song")]
            }
            let picks = likes.map { Pick(track: $0.track, scorecard: nil) }
            return picks.enumerated().map { i, p in
                Row(id: p.id, title: p.track.title, subtitle: p.track.channel, trailing: .heart) { [weak self] in
                    self?.play(picks, at: i, mode: .sequential, query: nil)
                }
            }

        case .history:
            if history.isEmpty {
                return [Row(id: "empty", title: "Nothing played yet", subtitle: "Songs you play show up here")]
            }
            return history.map { h in
                Row(id: h.track.videoId, title: h.track.title, subtitle: h.scorecard.map { "“\($0.query)”" } ?? h.track.channel, trailing: h.scorecard.map { Row.Trailing.score($0.score) } ?? Row.Trailing.none) { [weak self] in
                    self?.play([h.pick], at: 0, mode: .relevance, query: h.scorecard?.query)
                }
            }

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
                Row(id: "theme", title: "Theme", subtitle: "Press to cycle the body colour", trailing: .text(settings.theme.name)) { [weak self] in
                    guard let self else { return }
                    self.settings.cycleTheme()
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
                Row(id: "clear", title: "Clear Recent Searches") { [weak self] in
                    guard let self else { return }
                    self.local.recentSearches = []
                    self.persist()
                    self.toast = "Recent searches cleared"
                },
                Row(id: "about", title: "About Musie", subtitle: "Music from YouTube · picks scored by AI"),
            ]
        }
    }

    // MARK: Actions

    func play(_ picks: [Pick], at index: Int, mode: QueueMode, query: String?) {
        player.play(picks, startAt: index, mode: mode, query: query)
        if screen != .nowPlaying { push(.nowPlaying) }
    }

    func runSearch(_ query: String) {
        local.remember(search: query)
        persist()
        perform("Scoring songs for “\(query)”…") { [self] in
            let result = try await api.search(query: query, exclude: [], round: 0)
            local.lastResults = result
            persist()
            if result.picks.isEmpty {
                toast = "No songs found. Try other words."
            } else {
                push(.results(result))
            }
        }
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
        perform("Saving mix…") { [self] in
            let saved = try await api.createPlaylist(name: r.playlistName, mood: r.query, description: r.interpretation, picks: picks.isEmpty ? Array(r.picks.prefix(10)) : picks)
            upsert(saved.summary)
            toast = "Saved “\(saved.name)” (\(saved.trackCount) songs)"
        }
    }

    func generateMix(mood: String?) {
        perform(mood == nil ? "Mixing from your likes…" : "Building your mix…") { [self] in
            let mix = try await api.generatePlaylist(mood: mood)
            upsert(mix.summary)
            if case .mixes = screen { menu() }
            push(.playlist(mix))
        }
    }

    private func openPlaylists() {
        push(.playlists)
        Task {
            if let fetched = try? await api.playlists() {
                playlists = fetched
                local.playlists = fetched
                persist()
                clampSelection()
            }
        }
    }

    private func openPlaylist(_ id: String) {
        perform("Opening mix…") { [self] in
            push(.playlist(try await api.playlist(id: id)))
        }
    }

    private func deletePlaylist(_ p: PlaylistDetail) {
        guard pendingDelete == p.id else {
            pendingDelete = p.id
            return
        }
        perform("Deleting…") { [self] in
            try await api.deletePlaylist(id: p.id)
            playlists.removeAll { $0.id == p.id }
            local.playlists = playlists
            persist()
            menu()
            toast = "Deleted “\(p.name)”"
        }
    }

    private func openLiked() {
        push(.liked)
        Task {
            if let fetched = try? await api.likes() {
                likes = fetched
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

    func toggleLike(_ pick: Pick) {
        let liked = !likedIds.contains(pick.id)
        if liked {
            local.likedIds.append(pick.id)
            likes.insert(LikeItem(likedAt: ISO8601DateFormatter().string(from: Date()), track: pick.track), at: 0)
        } else {
            local.likedIds.removeAll { $0 == pick.id }
            likes.removeAll { $0.track.videoId == pick.id }
        }
        persist()
        toast = liked ? "Added to Liked Songs" : "Removed from Liked Songs"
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
    }
}
