import Foundation

struct APIError: LocalizedError, Equatable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// Everything the app asks of the musie-api server. A protocol so tests and previews can fake it.
protocol MusieAPI: Sendable {
    func search(query: String, exclude: [String], round: Int) async throws -> SearchResponse
    /// Songs on YouTube for a typed title, artist or lyric, each scored for relevance.
    func songs(query: String) async throws -> SearchResponse
    /// The most popular music on YouTube right now.
    func trending() async throws -> [Pick]
    /// A playlist the AI curates from one song (cached on the server for a week per song).
    func inspired(title: String, artist: String) async throws -> InspiredPlaylist
    /// The official YouTube videos for up to four inspired songs, in order.
    func playInspired(_ songs: [InspiredSong]) async throws -> InspiredPlay
    /// A mood's playlist, curated by the AI and shaped by this listener's plays in that mood.
    /// `fresh` asks for new picks now.
    func moodPlaylist(mood: String, fresh: Bool) async throws -> MoodPlaylist
    /// Tells the server how a mood song went, so the next playlist for that mood fits better.
    func moodFeedback(mood: String, title: String, artist: String, signal: MoodSignal) async throws
    func playlists() async throws -> [PlaylistSummary]
    func playlist(id: String) async throws -> PlaylistDetail
    func createPlaylist(name: String, mood: String, description: String, picks: [Pick]) async throws -> PlaylistDetail
    func generatePlaylist(mood: String?) async throws -> PlaylistDetail
    func deletePlaylist(id: String) async throws
    func logPlay(_ pick: Pick, query: String?) async throws
    func history() async throws -> [HistoryItem]
    func likes() async throws -> [LikeItem]
    func setLiked(_ liked: Bool, videoId: String) async throws
    func health() async throws -> ServerHealth
    // Friends: anonymous, by six-character code.
    func friendProfile() async throws -> FriendProfile
    func setFriendName(_ name: String) async throws -> FriendProfile
    /// Your profile photo as a small JPEG; nil takes it away.
    func setAvatar(_ jpeg: Data?) async throws -> FriendProfile
    func addFriend(code: String) async throws -> FriendSnapshot
    func friends() async throws -> [FriendSnapshot]
    func removeFriend(id: String) async throws
    /// Tells friends what's playing (nil: nothing).
    func shareNowPlaying(_ song: NowPlayingSnapshot?) async throws
}

/// Your friend code and the name friends see.
struct FriendProfile: Codable, Equatable {
    let code: String
    let name: String?
    /// When your photo last changed on the server, or nil for none.
    var avatarAt: Double? = nil
}

/// Fakes and previews needn't know about friends or moods.
extension MusieAPI {
    func moodPlaylist(mood: String, fresh: Bool) async throws -> MoodPlaylist { throw APIError(status: 0, message: "Moods aren't available.") }
    func moodFeedback(mood: String, title: String, artist: String, signal: MoodSignal) async throws {}
    func friendProfile() async throws -> FriendProfile { throw APIError(status: 0, message: "Friends aren't available.") }
    func setFriendName(_ name: String) async throws -> FriendProfile { throw APIError(status: 0, message: "Friends aren't available.") }
    func setAvatar(_ jpeg: Data?) async throws -> FriendProfile { throw APIError(status: 0, message: "Friends aren't available.") }
    func addFriend(code: String) async throws -> FriendSnapshot { throw APIError(status: 0, message: "Friends aren't available.") }
    func friends() async throws -> [FriendSnapshot] { [] }
    func removeFriend(id: String) async throws {}
    func shareNowPlaying(_ song: NowPlayingSnapshot?) async throws {}
}

protocol TokenStore: Sendable {
    func load() -> String?
    func save(_ token: String?)
}

/// Talks to the Supabase Edge Function. The phone holds only an anonymous device token; the
/// OpenAI and YouTube keys never leave the server.
actor HTTPMusieAPI: MusieAPI {
    private let baseURL: URL
    private let session: URLSession
    private let tokens: TokenStore
    private var registering: Task<String, Error>?

    init(baseURL: URL, session: URLSession = .shared, tokens: TokenStore) {
        self.baseURL = baseURL
        self.session = session
        self.tokens = tokens
    }

    // MARK: Endpoints

    func search(query: String, exclude: [String], round: Int) async throws -> SearchResponse {
        try await send("POST", "/search", body: ["query": query, "exclude": exclude, "round": round])
    }

    func songs(query: String) async throws -> SearchResponse {
        try await send("POST", "/songs", body: ["query": query])
    }

    func trending() async throws -> [Pick] {
        struct Wrapper: Decodable { let picks: [Pick] }
        let w: Wrapper = try await send("GET", "/trending")
        return w.picks
    }

    func inspired(title: String, artist: String) async throws -> InspiredPlaylist {
        try await send("POST", "/inspired", body: ["title": title, "artist": artist])
    }

    func playInspired(_ songs: [InspiredSong]) async throws -> InspiredPlay {
        try await send("POST", "/inspired/play", body: ["songs": songs.prefix(4).map { ["title": $0.title, "artist": $0.artist] }])
    }

    func moodPlaylist(mood: String, fresh: Bool) async throws -> MoodPlaylist {
        try await send("POST", "/moods/playlist", body: ["mood": mood, "fresh": fresh])
    }

    func moodFeedback(mood: String, title: String, artist: String, signal: MoodSignal) async throws {
        let _: OK = try await send("POST", "/moods/feedback", body: ["mood": mood, "title": title, "artist": artist, "signal": signal.rawValue])
    }

    func playlists() async throws -> [PlaylistSummary] {
        struct Wrapper: Decodable { let playlists: [PlaylistSummary] }
        let w: Wrapper = try await send("GET", "/playlists")
        return w.playlists
    }

    func playlist(id: String) async throws -> PlaylistDetail {
        try await send("GET", "/playlists/\(id)")
    }

    func createPlaylist(name: String, mood: String, description: String, picks: [Pick]) async throws -> PlaylistDetail {
        let items: [[String: Any]] = picks.map { p in
            var item: [String: Any] = ["videoId": p.track.videoId]
            if let s = p.scorecard { item["scorecardId"] = s.id }
            return item
        }
        return try await send("POST", "/playlists", body: ["name": name, "mood": mood, "description": description, "items": items])
    }

    func generatePlaylist(mood: String?) async throws -> PlaylistDetail {
        try await send("POST", "/playlists/generate", body: ["mood": mood ?? ""])
    }

    func deletePlaylist(id: String) async throws {
        let _: OK = try await send("DELETE", "/playlists/\(id)")
    }

    func logPlay(_ pick: Pick, query: String?) async throws {
        var body: [String: Any] = ["videoId": pick.track.videoId]
        if let s = pick.scorecard { body["scorecardId"] = s.id }
        if let query { body["query"] = query }
        let _: OK = try await send("POST", "/history", body: body)
    }

    func history() async throws -> [HistoryItem] {
        struct Wrapper: Decodable { let items: [HistoryItem] }
        let w: Wrapper = try await send("GET", "/history")
        return w.items
    }

    func likes() async throws -> [LikeItem] {
        struct Wrapper: Decodable { let items: [LikeItem] }
        let w: Wrapper = try await send("GET", "/likes")
        return w.items
    }

    func setLiked(_ liked: Bool, videoId: String) async throws {
        let _: OK = try await send("POST", "/likes", body: ["videoId": videoId, "liked": liked])
    }

    func health() async throws -> ServerHealth {
        try await send("GET", "/health", authenticated: false)
    }

    func friendProfile() async throws -> FriendProfile {
        try await send("GET", "/friends/me")
    }

    func setFriendName(_ name: String) async throws -> FriendProfile {
        try await send("POST", "/friends/me", body: ["name": name])
    }

    func setAvatar(_ jpeg: Data?) async throws -> FriendProfile {
        try await send("POST", "/friends/me/avatar", body: ["avatar": jpeg.map { $0.base64EncodedString() as Any } ?? NSNull()])
    }

    func addFriend(code: String) async throws -> FriendSnapshot {
        struct Wrapper: Decodable { let friend: FriendSnapshot }
        let w: Wrapper = try await send("POST", "/friends", body: ["code": FriendCode.normalize(code)])
        return w.friend
    }

    func friends() async throws -> [FriendSnapshot] {
        struct Wrapper: Decodable { let friends: [FriendSnapshot] }
        let w: Wrapper = try await send("GET", "/friends")
        return w.friends
    }

    func removeFriend(id: String) async throws {
        let _: OK = try await send("DELETE", "/friends/\(id)")
    }

    func shareNowPlaying(_ song: NowPlayingSnapshot?) async throws {
        var body: [String: Any] = ["clear": true]
        if let song {
            body = ["videoId": song.videoId, "title": song.title, "artist": song.artist, "playing": song.isPlaying, "duration": song.duration]
            if let art = song.artworkURL { body["artworkUrl"] = art }
        }
        let _: OK = try await send("POST", "/now-playing", body: body)
    }

    // MARK: Plumbing

    private struct OK: Decodable {}
    private struct ErrorBody: Decodable { let error: String }
    private struct Registration: Decodable { let token: String }

    func makeRequest(_ method: String, _ path: String, body: [String: Any]?, token: String?) throws -> URLRequest {
        let isFriends = path.hasPrefix("/friends") || path == "/now-playing"
        let base = isFriends ? MusieShared.friendsURL(for: baseURL) : baseURL
        var request = URLRequest(url: base.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Musie-Token") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil, authenticated: Bool = true) async throws -> T {
        let token = authenticated ? try await deviceToken() : nil
        do {
            return try await perform(try makeRequest(method, path, body: body, token: token))
        } catch let error as APIError where error.status == 401 && authenticated {
            // The server forgot this device (or the token was revoked): register again once.
            tokens.save(nil)
            let fresh = try await deviceToken()
            return try await perform(try makeRequest(method, path, body: body, token: fresh))
        }
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError(status: 0, message: "Can't reach Musie right now. Check your connection.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "Something went wrong (\(status))."
            throw APIError(status: status, message: message)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(status: status, message: "Musie got an unexpected reply from the server.")
        }
    }

    private func deviceToken() async throws -> String {
        if let token = tokens.load() { return token }
        if let registering { return try await registering.value }
        let task = Task { () throws -> String in
            let reg: Registration = try await perform(try makeRequest("POST", "/register", body: [:], token: nil))
            tokens.save(reg.token)
            return reg.token
        }
        registering = task
        defer { registering = nil }
        return try await task.value
    }
}
