import Foundation

enum QueueMode: String, Codable {
    /// Mood search results: always play the best-scoring song not heard yet.
    case relevance
    /// Playlists, likes: play in order.
    case sequential
}

/// What Musie plays and what comes next. Pure value type so the auto-play rules are unit tested.
struct PlayQueue: Codable, Equatable {
    enum Next: Equatable {
        case play(Int)
        /// Nothing good enough is left: ask the server for another round of picks for `query`.
        case refill
        case end
    }

    private(set) var picks: [Pick] = []
    private(set) var currentIndex: Int?
    /// Video ids in the order they started playing, for "previous".
    private(set) var played: [String] = []
    private(set) var mode: QueueMode = .relevance
    private(set) var query: String?
    private(set) var round = 0
    /// The playlist being played (a saved or AI playlist, Liked Songs), or nil. While set, what comes
    /// next is only that playlist's songs, in its order.
    private(set) var playlist: String?

    var current: Pick? {
        guard let i = currentIndex, picks.indices.contains(i) else { return nil }
        return picks[i]
    }

    var allIds: [String] { picks.map(\.id) }
    var isEmpty: Bool { picks.isEmpty }

    mutating func load(_ newPicks: [Pick], startAt index: Int, mode: QueueMode, query: String?, playlist: String? = nil) {
        var seen = Set<String>()
        picks = newPicks.filter { seen.insert($0.id).inserted }
        self.mode = mode
        self.query = query
        self.playlist = playlist
        round = 0
        played = []
        currentIndex = nil
        if let chosen = newPicks[safe: index], let i = picks.firstIndex(where: { $0.id == chosen.id }) {
            start(at: i)
        } else if !picks.isEmpty {
            start(at: 0)
        }
    }

    mutating func clear() {
        self = PlayQueue()
    }

    /// Appends a refill round, skipping songs already queued. Returns how many were added.
    @discardableResult
    mutating func append(_ more: [Pick]) -> Int {
        let known = Set(allIds)
        var seen = Set<String>()
        let fresh = more.filter { !known.contains($0.id) && seen.insert($0.id).inserted }
        picks.append(contentsOf: fresh)
        round += 1
        return fresh.count
    }

    /// Decides what follows the current song. In relevance mode that is the highest-scoring song
    /// not played yet, if it clears `threshold`; otherwise a refill (when there is a query to refill
    /// from) or the best remaining song.
    func nextDecision(threshold: Int, allowRefill: Bool = true) -> Next {
        let playedSet = Set(played)
        let remaining = picks.indices.filter { !playedSet.contains(picks[$0].id) && $0 != currentIndex }
        switch mode {
        case .sequential:
            let after = remaining.filter { $0 > (currentIndex ?? -1) }
            if let i = after.first { return .play(i) }
            if allowRefill, query != nil { return .refill }
            return .end
        case .relevance:
            let best = remaining.max { a, b in
                let sa = picks[a].score ?? 0, sb = picks[b].score ?? 0
                return sa == sb ? a > b : sa < sb
            }
            if let i = best, (picks[i].score ?? 0) >= threshold { return .play(i) }
            if allowRefill, query != nil { return .refill }
            if let i = best { return .play(i) }
            return .end
        }
    }

    /// The song auto-play would pick next, for the "Up next" line.
    func upNext(threshold: Int) -> Pick? {
        if case let .play(i) = nextDecision(threshold: threshold, allowRefill: false) { return picks[i] }
        return nil
    }

    /// The playlist's songs after the one playing, in the playlist's order (empty when not playing a playlist).
    var playlistAhead: [Pick] {
        guard playlist != nil else { return [] }
        return Array(picks.dropFirst((currentIndex ?? -1) + 1))
    }

    /// The whole playlist being played, in its order, so songs already heard stay listed (empty when not playing a playlist).
    var playlistSongs: [Pick] {
        playlist == nil ? [] : picks
    }

    /// Moves to `index` and records it as played.
    mutating func start(at index: Int) {
        guard picks.indices.contains(index) else { return }
        currentIndex = index
        let id = picks[index].id
        if played.last != id { played.append(id) }
    }

    /// Steps back to the song played before the current one. Returns false at the start.
    mutating func goBack() -> Bool {
        guard played.count >= 2 else { return false }
        played.removeLast()
        guard let previousId = played.last, let i = picks.firstIndex(where: { $0.id == previousId }) else { return false }
        currentIndex = i
        return true
    }

    /// True when auto-play is close to running out of well-scored songs and should fetch more early.
    func shouldPrefetch(threshold: Int) -> Bool {
        guard mode == .relevance, query != nil else { return false }
        let playedSet = Set(played)
        let good = picks.filter { !playedSet.contains($0.id) && ($0.score ?? 0) >= threshold }
        return good.count < 2
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
