import XCTest
import UIKit
@testable import Musie

// MARK: Fixtures

func makePick(_ id: String, score: Int?, query: String = "rainy night drive") -> Pick {
    let track = Track(videoId: id, title: "Song \(id)", channel: "Artist \(id)", thumbnailUrl: nil, durationSeconds: 200)
    let card = score.map { Scorecard(id: "sc-\(id)", videoId: id, query: query, score: $0, reasons: ["Moody synths", "Slow tempo"], tags: ["night"], createdAt: "2026-12-06T00:00:00Z") }
    return Pick(track: track, scorecard: card)
}

/// A fake server, so app logic can be tested without the network.
final class FakeAPI: MusieAPI, @unchecked Sendable {
    var searchCalls: [(query: String, exclude: [String], round: Int)] = []
    var nextSearch: SearchResponse?
    var liked: [(Bool, String)] = []
    var songCalls: [String] = []
    var nextSongs: [Pick] = []
    var trendingPicks: [Pick] = []
    var avatarUploads: [Data?] = []
    func setAvatar(_ jpeg: Data?) async throws -> FriendProfile {
        avatarUploads.append(jpeg)
        return FriendProfile(code: "K7Q4F2", name: "Nick", avatarAt: jpeg == nil ? nil : 1_800_000_000)
    }

    func search(query: String, exclude: [String], round: Int) async throws -> SearchResponse {
        searchCalls.append((query, exclude, round))
        if let nextSearch { return nextSearch }
        throw APIError(status: 503, message: "offline")
    }
    func songs(query: String) async throws -> SearchResponse {
        songCalls.append(query)
        return SearchResponse(query: query, interpretation: "", playlistName: query, moodTags: [], picks: nextSongs)
    }
    func trending() async throws -> [Pick] { trendingPicks }
    var inspiredCalls: [(title: String, artist: String)] = []
    var nextInspired: InspiredPlaylist?
    var playInspiredCalls: [[String]] = []
    /// Song title → the pick YouTube "finds" for it; songs not listed come back missing.
    var inspiredVideos: [String: Pick] = [:]
    func inspired(title: String, artist: String) async throws -> InspiredPlaylist {
        inspiredCalls.append((title, artist))
        if let nextInspired { return nextInspired }
        throw APIError(status: 503, message: "offline")
    }
    func playInspired(_ songs: [InspiredSong]) async throws -> InspiredPlay {
        playInspiredCalls.append(songs.map(\.title))
        return InspiredPlay(
            picks: songs.compactMap { inspiredVideos[$0.title] },
            missing: songs.filter { inspiredVideos[$0.title] == nil }.map { InspiredPlay.Song(title: $0.title, artist: $0.artist) }
        )
    }
    var moodCalls: [(mood: String, fresh: Bool)] = []
    var nextMood: MoodPlaylist?
    var moodSignals: [(mood: String, title: String, signal: MoodSignal)] = []
    func moodPlaylist(mood: String, fresh: Bool) async throws -> MoodPlaylist {
        moodCalls.append((mood, fresh))
        if let nextMood { return nextMood }
        throw APIError(status: 503, message: "offline")
    }
    func moodFeedback(mood: String, title: String, artist: String, signal: MoodSignal) async throws {
        moodSignals.append((mood, title, signal))
    }
    func playlists() async throws -> [PlaylistSummary] { [] }
    func playlist(id: String) async throws -> PlaylistDetail { throw APIError(status: 404, message: "nope") }
    func createPlaylist(name: String, mood: String, description: String, picks: [Pick]) async throws -> PlaylistDetail {
        PlaylistDetail(id: "p1", name: name, mood: mood, description: description, isGenerated: false, trackCount: picks.count, updatedAt: "", items: picks)
    }
    func generatePlaylist(mood: String?) async throws -> PlaylistDetail {
        PlaylistDetail(id: "g1", name: "Mix", mood: mood ?? "", description: "", isGenerated: true, trackCount: 1, updatedAt: "", items: [makePick("aaaaaaaaaaa", score: 90)])
    }
    var deletedPlaylists: [String] = []
    func deletePlaylist(id: String) async throws { deletedPlaylists.append(id) }
    func logPlay(_ pick: Pick, query: String?) async throws {}
    func history() async throws -> [HistoryItem] { [] }
    var likeItems: [LikeItem] = []
    func likes() async throws -> [LikeItem] { likeItems }
    func setLiked(_ liked: Bool, videoId: String) async throws { self.liked.append((liked, videoId)) }
    func health() async throws -> ServerHealth { ServerHealth(ok: true, database: true, openai: true, youtube: true) }
}

final class MemoryTokens: TokenStore, @unchecked Sendable {
    var token: String?
    func load() -> String? { token }
    func save(_ token: String?) { self.token = token }
}

// MARK: Wheel

final class WheelMathTests: XCTestCase {
    let c = CGPoint(x: 100, y: 100)

    func testAnglesStartAtTwelveAndGoClockwise() {
        XCTAssertEqual(WheelMath.angle(of: CGPoint(x: 100, y: 0), center: c), 0, accuracy: 0.001)
        XCTAssertEqual(WheelMath.angle(of: CGPoint(x: 200, y: 100), center: c), 90, accuracy: 0.001)
        XCTAssertEqual(WheelMath.angle(of: CGPoint(x: 100, y: 200), center: c), 180, accuracy: 0.001)
        XCTAssertEqual(WheelMath.angle(of: CGPoint(x: 0, y: 100), center: c), 270, accuracy: 0.001)
    }

    func testDeltaTakesTheShortWayAcrossTwelve() {
        XCTAssertEqual(WheelMath.delta(from: 350, to: 10), 20, accuracy: 0.001)
        XCTAssertEqual(WheelMath.delta(from: 10, to: 350), -20, accuracy: 0.001)
        XCTAssertEqual(WheelMath.delta(from: 90, to: 180), 90, accuracy: 0.001)
    }

    func testZones() {
        func zone(_ x: CGFloat, _ y: CGFloat) -> WheelZone {
            WheelMath.zone(of: CGPoint(x: x, y: y), center: c, outerRadius: 100, innerRadius: 38)
        }
        XCTAssertEqual(zone(100, 20), .menu)
        XCTAssertEqual(zone(180, 100), .next)
        XCTAssertEqual(zone(100, 180), .playPause)
        XCTAssertEqual(zone(20, 100), .previous)
        XCTAssertEqual(zone(110, 105), .center)
        XCTAssertEqual(zone(0, 0), .outside)
    }

    func testStepAccumulatorCarriesRemainder() {
        var acc = StepAccumulator(degreesPerStep: 18)
        XCTAssertEqual(acc.add(10), 0)
        XCTAssertEqual(acc.add(10), 1)
        XCTAssertEqual(acc.residual, 2, accuracy: 0.001)
        XCTAssertEqual(acc.add(-40), -2)
        XCTAssertEqual(acc.residual, -2, accuracy: 0.001)
        XCTAssertEqual(acc.add(56), 3)
        XCTAssertEqual(acc.residual, 0, accuracy: 0.001)
        acc.reset()
        XCTAssertEqual(acc.residual, 0)
    }
}

// MARK: Queue

final class PlayQueueTests: XCTestCase {
    func testRelevanceModePlaysBestUnplayedAboveThreshold() {
        var q = PlayQueue()
        q.load([makePick("a", score: 70), makePick("b", score: 95), makePick("c", score: 82), makePick("d", score: 40)], startAt: 1, mode: .relevance, query: "x")
        XCTAssertEqual(q.current?.id, "b")
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(2))
        q.start(at: 2)
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(0))
        q.start(at: 0)
        // Only "d" (40) left: below threshold, so fetch more.
        XCTAssertEqual(q.nextDecision(threshold: 60), .refill)
        // When refilling is not allowed, settle for the best remaining.
        XCTAssertEqual(q.nextDecision(threshold: 60, allowRefill: false), .play(3))
    }

    func testRelevanceWithoutQueryPlaysRemainingThenEnds() {
        var q = PlayQueue()
        q.load([makePick("a", score: 90), makePick("b", score: 20)], startAt: 0, mode: .relevance, query: nil)
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(1))
        q.start(at: 1)
        XCTAssertEqual(q.nextDecision(threshold: 60), .end)
    }

    func testTiesKeepListOrder() {
        var q = PlayQueue()
        q.load([makePick("a", score: 50), makePick("b", score: 80), makePick("c", score: 80)], startAt: 0, mode: .relevance, query: nil)
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(1))
    }

    func testSequentialModePlaysInOrder() {
        var q = PlayQueue()
        q.load([makePick("a", score: nil), makePick("b", score: nil), makePick("c", score: nil)], startAt: 1, mode: .sequential, query: nil)
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(2))
        q.start(at: 2)
        XCTAssertEqual(q.nextDecision(threshold: 60), .end)
    }

    func testAppendSkipsDuplicatesAndCountsRounds() {
        var q = PlayQueue()
        q.load([makePick("a", score: 90), makePick("a", score: 90)], startAt: 0, mode: .relevance, query: "x")
        XCTAssertEqual(q.picks.count, 1)
        XCTAssertEqual(q.append([makePick("a", score: 99), makePick("b", score: 88), makePick("b", score: 88)]), 1)
        XCTAssertEqual(q.round, 1)
        XCTAssertEqual(q.nextDecision(threshold: 60), .play(1))
    }

    func testGoBackReturnsToPreviousSong() {
        var q = PlayQueue()
        q.load([makePick("a", score: 90), makePick("b", score: 80)], startAt: 0, mode: .relevance, query: nil)
        XCTAssertFalse(q.goBack())
        q.start(at: 1)
        XCTAssertTrue(q.goBack())
        XCTAssertEqual(q.current?.id, "a")
    }

    func testUpNextAndPrefetch() {
        var q = PlayQueue()
        q.load([makePick("a", score: 90), makePick("b", score: 75), makePick("c", score: 30)], startAt: 0, mode: .relevance, query: "x")
        XCTAssertEqual(q.upNext(threshold: 60)?.id, "b")
        XCTAssertTrue(q.shouldPrefetch(threshold: 60))
        XCTAssertFalse(q.shouldPrefetch(threshold: 20))
    }

    func testQueueSurvivesCodableRoundTrip() throws {
        var q = PlayQueue()
        q.load([makePick("a", score: 90), makePick("b", score: 75)], startAt: 1, mode: .relevance, query: "x")
        let decoded = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(decoded, q)
        XCTAssertEqual(decoded.current?.id, "b")
    }
}

// MARK: Models and API

final class DecodingTests: XCTestCase {
    func testDecodesSearchResponseFromServer() throws {
        let json = """
        {"query":"rainy night drive","interpretation":"Slow synthwave","playlistName":"Wet Asphalt","moodTags":["night"],
         "picks":[{"track":{"videoId":"abcdefghijk","title":"Nightcall","channel":"Kavinsky","thumbnailUrl":null,"durationSeconds":258},
                   "scorecard":{"id":"0b8f","videoId":"abcdefghijk","query":"rainy night drive","score":94,"reasons":["Pulsing synths","Driving at night"],"tags":["synthwave"],"createdAt":"2026-12-06T00:00:00.000Z"}}]}
        """
        let r = try JSONDecoder().decode(SearchResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.picks.first?.score, 94)
        XCTAssertEqual(r.picks.first?.track.durationSeconds, 258)
    }

    func testDecodesPlaylistWithUnscoredItems() throws {
        let json = """
        {"id":"p","name":"Mix","mood":"","description":"","isGenerated":true,"trackCount":1,"updatedAt":"",
         "items":[{"track":{"videoId":"abcdefghijk","title":"T","channel":"C","thumbnailUrl":"https://i.ytimg.com/x.jpg","durationSeconds":null},"scorecard":null}]}
        """
        let p = try JSONDecoder().decode(PlaylistDetail.self, from: Data(json.utf8))
        XCTAssertNil(p.items.first?.scorecard)
        XCTAssertEqual(p.summary.trackCount, 1)
    }

    func testFormatting() {
        XCTAssertEqual(Format.duration(187), "3:07")
        XCTAssertEqual(Format.duration(3723), "1:02:03")
        XCTAssertEqual(Format.duration(.nan), "0:00")
        XCTAssertEqual(Format.verdict(95), "Perfect fit")
        XCTAssertEqual(Format.verdict(61), "Good match")
        XCTAssertEqual(Format.verdict(10), "Off-mood")
    }

    func testHealthSummary() {
        XCTAssertEqual(ServerHealth(ok: true, database: true, openai: true, youtube: false).summary, "Needs YouTube key")
        XCTAssertEqual(ServerHealth(ok: true, database: true, openai: true, youtube: true).summary, "All systems go")
    }

    func testRequestsCarryDeviceTokenAndJSON() async throws {
        let api = HTTPMusieAPI(baseURL: URL(string: "https://example.com/functions/v1/musie-api")!, tokens: MemoryTokens())
        let request = try await api.makeRequest("POST", "/search", body: ["query": "x"], token: "tok")
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/functions/v1/musie-api/search")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Musie-Token"), "tok")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["query"] as? String, "x")
    }
}

// MARK: Persistence

final class PersistenceTests: XCTestCase {
    func testRecentSearchesDedupeAndCap() {
        var s = LocalState()
        for i in 0..<12 { s.remember(search: "mood \(i)") }
        s.remember(search: "MOOD 5")
        XCTAssertEqual(s.recentSearches.count, LocalState.maxRecent)
        XCTAssertEqual(s.recentSearches.first, "MOOD 5")
        XCTAssertEqual(s.recentSearches.filter { $0.lowercased() == "mood 5" }.count, 1)
        s.remember(search: "   ")
        XCTAssertEqual(s.recentSearches.first, "MOOD 5")
    }

    func testLocalStoreRoundTrip() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-\(UUID().uuidString).json")
        let store = LocalStore(url: url)
        XCTAssertEqual(store.load(), LocalState())
        var s = LocalState()
        s.remember(search: "summer heartbreak")
        s.likedIds = ["abcdefghijk"]
        store.save(s)
        XCTAssertEqual(store.load(), s)
    }

    func testSettingsDefaultsAndThresholdCycle() {
        let defaults = UserDefaults(suiteName: "musie-tests-\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults)
        XCTAssertTrue(settings.autoplay)
        XCTAssertEqual(settings.threshold, 60)
        settings.cycleThreshold()
        XCTAssertEqual(settings.threshold, 70)
        settings.threshold = 90
        settings.cycleThreshold()
        XCTAssertEqual(settings.threshold, 50)
        XCTAssertEqual(Settings(defaults: defaults).threshold, 50)
    }

    func testThemeDefaultsCyclesAndPersists() {
        let defaults = UserDefaults(suiteName: "musie-tests-\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.theme, .classic)
        XCTAssertEqual(BodyTheme.allCases.count, 7)
        settings.cycleTheme()
        XCTAssertEqual(settings.theme, .lime)
        XCTAssertEqual(Settings(defaults: defaults).theme, .lime)
        settings.theme = .sunshine
        settings.cycleTheme()
        XCTAssertEqual(settings.theme, .classic)
    }
}

// MARK: Navigation

@MainActor
final class AppModelTests: XCTestCase {
    func makeModel() -> (AppModel, FakeAPI) {
        let api = FakeAPI()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-tests-\(UUID().uuidString)")!)
        Haptics.enabled = false
        return (AppModel(api: api, settings: settings, store: LocalStore(url: url)), api)
    }

    func testCanGoBackOnlyBelowHome() {
        let (model, _) = makeModel()
        XCTAssertFalse(model.canGoBack)
        model.push(.settings)
        XCTAssertTrue(model.canGoBack)
        model.menu()
        XCTAssertFalse(model.canGoBack)
    }

    func testWheelMovesSelectionWithinBounds() {
        let (model, _) = makeModel()
        let count = model.rows(for: .main).count
        model.scroll(by: -3)
        XCTAssertEqual(model.selection, 0)
        model.scroll(by: 2)
        XCTAssertEqual(model.selection, 2)
        model.scroll(by: 50)
        XCTAssertEqual(model.selection, count - 1)
    }

    func testSelectPushesAndMenuPops() {
        let (model, _) = makeModel()
        model.select() // "Search"
        XCTAssertEqual(model.screen, .search)
        XCTAssertTrue(model.rows(for: .search).first?.isTextField == true)
        XCTAssertTrue(model.textFocused, "Search opens with the keyboard up")
        model.select() // focuses the text field
        XCTAssertTrue(model.textFocused)
        model.menu()
        XCTAssertEqual(model.screen, .main)
        model.menu() // no-op at the root
        XCTAssertEqual(model.screen, .main)
    }

    func testMenuClearsTypedTextBeforeGoingBack() {
        let (model, _) = makeModel()
        model.push(.search)
        model.text = "Sam Smith"
        model.menu()
        XCTAssertEqual(model.screen, .search, "First press clears the field")
        XCTAssertEqual(model.text, "")
        XCTAssertTrue(model.textFocused)
        model.menu()
        XCTAssertEqual(model.screen, .main)
    }

    func testResultsRowsShowScoresAndPlayStartsQueue() {
        let (model, _) = makeModel()
        let response = SearchResponse(query: "q", interpretation: "i", playlistName: "P", moodTags: [], picks: [makePick("aaaaaaaaaaa", score: 91), makePick("bbbbbbbbbbb", score: 64)])
        model.push(.results(response))
        let rows = model.rows(for: .results(response))
        XCTAssertEqual(rows.map(\.id), ["playall", "save", "more", "aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(rows[3].trailing, .chevron, "Scores stay internal")
        model.activate(4)
        XCTAssertEqual(model.screen, .nowPlaying)
        XCTAssertEqual(model.player.current?.id, "bbbbbbbbbbb")
        XCTAssertEqual(model.player.upNext?.id, "aaaaaaaaaaa")
    }

    func testArtistSongListKeepsFillingIn() async throws {
        let (model, api) = makeModel()
        model.typingPause = .milliseconds(10)
        model.fillPause = .milliseconds(40)
        func song(_ id: String, _ title: String) -> Pick {
            Pick(track: Track(videoId: id, title: title, channel: "Cardi B", thumbnailUrl: nil, durationSeconds: 200), scorecard: nil)
        }
        let first = [song("aaaaaaaaaaa", "Up"), song("bbbbbbbbbbb", "Money"), song("ccccccccccc", "Bodak Yellow")]
        api.nextSongs = first
        model.push(.search)
        model.text = "Cardi B"
        // Wait for each answer rather than a fixed time: a slow CI machine takes longer.
        for _ in 0..<100 where model.live?.picks.count != 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.live?.picks.count, 3, "The server answers with the songs matched so far")
        model.scroll(by: 2) // highlight "Money"
        api.nextSongs = [song("ddddddddddd", "WAP")] + first + [song("eeeeeeeeeee", "I Like It")]
        for _ in 0..<100 where model.live?.picks.count != 5 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.live?.picks.count, 5, "Asked again until the whole list is there")
        XCTAssertEqual(model.rows(for: .search)[model.selection].title, "Money", "The highlight stays on the same song")
    }

    func testSearchShowsTrendingThenLiveScoredSongs() async throws {
        let (model, api) = makeModel()
        model.typingPause = .milliseconds(10)
        api.trendingPicks = [makePick("ttttttttttt", score: nil)]
        api.nextSongs = [makePick("aaaaaaaaaaa", score: 88), makePick("bbbbbbbbbbb", score: 61)]
        model.push(.search)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.rows(for: .search).map(\.id), ["field", "trend-ttttttttttt"])

        model.text = "b"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(api.songCalls.isEmpty, "One letter isn't enough to search")

        model.text = "billie"
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(api.songCalls, ["billie"])
        let rows = model.rows(for: .search)
        XCTAssertEqual(rows.map(\.id), ["field", "song-aaaaaaaaaaa", "song-bbbbbbbbbbb"])
        XCTAssertEqual(rows[1].trailing, .chevron, "Scores stay internal; order is the ranking")

        model.submitText() // Return lists the songs, the first highlighted; nothing plays yet
        XCTAssertEqual(model.screen, .search)
        XCTAssertNil(model.player.current, "Return never auto-plays a song")
        XCTAssertEqual(model.rows(for: .search)[model.selection].id, "song-aaaaaaaaaaa")
        XCTAssertEqual(model.local.recentSearches.first, "billie")

        model.select() // the centre button plays the highlighted song
        XCTAssertEqual(model.screen, .nowPlaying)
        XCTAssertEqual(model.player.current?.id, "aaaaaaaaaaa")
    }

    func testTitleBarJumpsBackToNowPlaying() {
        let (model, _) = makeModel()
        let response = SearchResponse(query: "q", interpretation: "i", playlistName: "P", moodTags: [], picks: [makePick("aaaaaaaaaaa", score: 91)])
        model.push(.results(response))
        model.activate(3) // plays the song and opens Now Playing
        XCTAssertEqual(model.screen, .nowPlaying)
        model.push(.settings)
        model.showNowPlaying()
        XCTAssertEqual(model.screen, .nowPlaying)
        XCTAssertEqual(model.stack.filter { $0 == .nowPlaying }.count, 1, "No duplicate Now Playing screens")
        model.menu()
        model.menu()
        model.showNowPlaying()
        XCTAssertEqual(model.screen, .nowPlaying)
    }

    func testAlbumMatchGuessesSongAndArtistFromVideo() {
        let a = AlbumMatch.guess(title: "FUERZA REGIDA - QUE NO QUEDE HUELLA (LIVE SESSION)", channel: "FUERZA REGIDA")
        XCTAssertEqual(a.song, "QUE NO QUEDE HUELLA")
        XCTAssertEqual(a.artist, "FUERZA REGIDA")
        let b = AlbumMatch.guess(title: "NEW LIFE (feat. Ye)", channel: "Don Toliver - Topic")
        XCTAssertEqual(b.song, "NEW LIFE")
        XCTAssertEqual(b.artist, "Don Toliver")
        let c = AlbumMatch.guess(title: "Billie Eilish - ocean eyes (Official Music Video)", channel: "BillieEilishVEVO")
        XCTAssertEqual(c.song, "ocean eyes")
        XCTAssertEqual(c.artist, "Billie Eilish")
    }

    func testAlbumMatchPicksTheRightArtistAndBigCover() {
        let results = [
            AlbumMatch.Result(trackName: "Que No Quede Huella", artistName: "Bronco", collectionName: "A Todo Galope", artworkUrl100: "https://x/a/100x100bb.jpg"),
            AlbumMatch.Result(trackName: "Que No Quede Huella", artistName: "Fuerza Regida", collectionName: "Pisteando Con La Regida, Vol. 4", artworkUrl100: "https://x/b/100x100bb.jpg"),
        ]
        let info = AlbumMatch.best(results, song: "QUE NO QUEDE HUELLA", artist: "FUERZA REGIDA")
        XCTAssertEqual(info?.album, "Pisteando Con La Regida, Vol. 4")
        XCTAssertEqual(info?.artworkURL?.absoluteString, "https://x/b/600x600bb.jpg")
        XCTAssertNil(AlbumMatch.best(results, song: "Something Else Entirely", artist: "Nobody"))
    }

    func testVideoIsOffByDefault() {
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-video-\(UUID().uuidString)")!)
        XCTAssertFalse(settings.showVideo)
    }

    func testRenamedMenus() {
        let (model, _) = makeModel()
        let titles = model.rows(for: .main).map(\.title)
        XCTAssertTrue(titles.contains("Search"))
        XCTAssertTrue(titles.contains("Playlists"))
        XCTAssertFalse(titles.contains("Mood Search"))
        XCTAssertEqual(Screen.playlists.title, "Playlists")
    }

    func testMainMenuOffersMoodInsteadOfNowPlaying() {
        let (model, _) = makeModel()
        // Moods are made from your likes: no likes, no Mood.
        XCTAssertFalse(model.rows(for: .main).map(\.id).contains("moods"))
        model.toggleLike(makePick("zzzzzzzzzzz", score: 80))
        let ids = model.rows(for: .main).map(\.id)
        // Mood sits right after Playlists.
        let mixes = try! XCTUnwrap(ids.firstIndex(of: "mixes"))
        XCTAssertEqual(Array(ids[mixes...].prefix(3)), ["mixes", "moods", "liked"])
        XCTAssertFalse(ids.contains("now"))
        model.activate(mixes + 1)
        XCTAssertEqual(model.screen, .moods)
        XCTAssertEqual(model.screen.title, "Mood")
        XCTAssertEqual(model.rows(for: .moods).count, Mood.all.count)
    }

    func testPlaylistsOpenOnTheNewestPlaylistTaggedNew() async throws {
        let (model, _) = makeModel()
        model.push(.playlists)
        XCTAssertEqual(model.rows(for: .playlists).map(\.id), ["new", "auto"])
        model.activate(1) // Auto Playlist from My Likes
        for _ in 0..<50 where model.newPlaylistId == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.newPlaylistId, "g1")
        XCTAssertEqual(model.playlistDetails["g1"]?.items.count, 1, "Its songs are kept for the Cover Flow")
        XCTAssertEqual(model.screen, .nowPlaying, "A new playlist starts playing straight away")
        model.menu()
        XCTAssertEqual(model.screen, .playlists)
        XCTAssertEqual(model.selection, AppModel.playlistActions, "Back on Playlists, the new one is in the middle")
        XCTAssertEqual(model.centredPlaylist?.id, "g1")
        XCTAssertEqual(model.rows(for: .playlists)[model.selection].subtitle, "Just made · 1 songs")
        // The centre button on a playlist cover plays it: no song list screen in between.
        model.activate(model.selection)
        XCTAssertEqual(model.screen, .nowPlaying)
        XCTAssertEqual(model.player.queue.playlist, "Mix")
        XCTAssertEqual(model.player.queue.currentIndex, 0)
    }

    func testHoldingCentreDeletesThePlaylistWithUndo() async throws {
        let (model, api) = makeModel()
        model.push(.playlists)
        model.activate(1)
        for _ in 0..<50 where model.newPlaylistId == nil { try await Task.sleep(for: .milliseconds(20)) }
        model.menu()
        XCTAssertEqual(model.centredPlaylist?.id, "g1")

        model.undoWindow = .milliseconds(300)
        model.deleteCentredPlaylist()
        XCTAssertTrue(model.playlists.isEmpty, "Gone from the Cover Flow at once")
        XCTAssertEqual(model.undoablePlaylist?.id, "g1")
        XCTAssertEqual(model.toast, "Deleted “Mix”")
        model.undoDelete()
        XCTAssertEqual(model.playlists.map(\.id), ["g1"], "Undo brings it back")
        XCTAssertEqual(model.centredPlaylist?.id, "g1")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(api.deletedPlaylists.isEmpty, "Nothing was sent to the server")

        model.undoWindow = .milliseconds(20)
        model.deleteCentredPlaylist()
        for _ in 0..<50 where api.deletedPlaylists.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(api.deletedPlaylists, ["g1"])
        XCTAssertNil(model.undoablePlaylist)
    }

    func testMoodSignalFromHowFarTheSongGot() {
        XCTAssertEqual(MoodModel.signal(furthest: 120, duration: 200), .played)
        XCTAssertEqual(MoodModel.signal(furthest: 198, duration: 200), .played)
        XCTAssertEqual(MoodModel.signal(furthest: 12, duration: 200), .skipped)
        XCTAssertNil(MoodModel.signal(furthest: 60, duration: 200))
    }

    func testMoodPlaylistLoadsPlaysAndLearnsFromALike() async {
        let (model, api) = makeModel()
        let songs = [
            InspiredSong(title: "September", artist: "Earth, Wind & Fire", year: 1978, album: nil, artworkUrl: nil),
            InspiredSong(title: "Treasure", artist: "Bruno Mars", year: 2013, album: nil, artworkUrl: nil),
        ]
        api.nextMood = MoodPlaylist(name: "Sunny Side Up", brief: "Bright pop", songs: songs, tunedBy: 0)
        api.inspiredVideos = ["September": makePick("aaaaaaaaaaa", score: 90), "Treasure": makePick("bbbbbbbbbbb", score: 90)]
        model.openMoods()
        model.activate(Mood.all.firstIndex { $0.id == "happy" }!)
        XCTAssertEqual(model.screen, .mood("happy"))
        for _ in 0..<100 where model.moods.playlist == nil { try? await Task.sleep(for: .milliseconds(10)) }
        let ids = model.rows(for: .mood("happy")).map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), ["mood-play", "mood-fresh"])
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(api.moodCalls.first?.mood, "happy")
        model.activate(0)
        for _ in 0..<100 where model.player.current == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.player.current?.id, "aaaaaaaaaaa")
        model.toggleLike(model.player.current!)
        for _ in 0..<100 where api.moodSignals.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(api.moodSignals.first?.signal, .liked)
        XCTAssertEqual(api.moodSignals.first?.title, "September")
    }

    func testMoodSongsFromLikesPlayTheirOwnVideoWithoutALookUp() async {
        let (model, api) = makeModel()
        var song = InspiredSong(title: "Sin Pijama", artist: "Becky G", year: nil, album: nil, artworkUrl: nil)
        song.videoId = "ccccccccccc"
        api.nextMood = MoodPlaylist(name: "Late Heat", brief: "Latin pop", songs: [song], tunedBy: 0)
        model.openMoods()
        model.activate(Mood.all.firstIndex { $0.id == "party" }!)
        for _ in 0..<100 where model.moods.playlist == nil { try? await Task.sleep(for: .milliseconds(10)) }
        model.activate(0)
        for _ in 0..<100 where model.player.current == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.player.current?.id, "ccccccccccc")
    }

    func testLikeTogglesLocallyAndOnServer() async throws {
        let (model, api) = makeModel()
        let pick = makePick("aaaaaaaaaaa", score: 80)
        model.toggleLike(pick)
        XCTAssertTrue(model.likedIds.contains(pick.id))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(api.liked.first?.0, true)
        model.toggleLike(pick)
        XCTAssertFalse(model.likedIds.contains(pick.id))
    }
}

// MARK: Scrubbing

final class ScrubberTests: XCTestCase {
    func testWheelMovesFromTheTargetNotTheStaleTime() {
        var s = Scrubber()
        let t0 = Date()
        XCTAssertEqual(s.step(1, current: 60, duration: 200, now: t0), 62)
        // The player still reports 60, but the next step builds on 62.
        XCTAssertEqual(s.step(1, current: 60, duration: 200, now: t0.addingTimeInterval(0.5)), 64)
        XCTAssertTrue(s.isScrubbing)
    }

    func testSpinningFasterMovesFurther() {
        XCTAssertEqual(Scrubber.secondsPerStep(sinceLastStep: nil), 2)
        XCTAssertEqual(Scrubber.secondsPerStep(sinceLastStep: 0.3), 2)
        XCTAssertEqual(Scrubber.secondsPerStep(sinceLastStep: 0.1), 4)
        XCTAssertEqual(Scrubber.secondsPerStep(sinceLastStep: 0.02), 6)
    }

    func testClampsToTheSong() {
        var s = Scrubber()
        XCTAssertEqual(s.move(by: -30, current: 10, duration: 200), 0)
        XCTAssertEqual(s.move(by: 500, current: 10, duration: 200), 199)
    }

    func testCommitsOnceThenIgnoresOldTimesUntilThePlayerArrives() {
        var s = Scrubber()
        let t0 = Date()
        _ = s.move(by: 40, current: 60, duration: 200)
        XCTAssertFalse(s.accept(reported: 60, now: t0))   // still scrubbing
        XCTAssertEqual(s.commit(now: t0), 100)
        XCTAssertNil(s.commit(now: t0))                   // only once
        XCTAssertFalse(s.accept(reported: 60.5, now: t0.addingTimeInterval(0.5)))  // old position
        XCTAssertTrue(s.accept(reported: 100.4, now: t0.addingTimeInterval(1)))    // arrived
        XCTAssertTrue(s.accept(reported: 101, now: t0.addingTimeInterval(1.5)))
    }

    func testGivesUpWaitingAfterThreeSeconds() {
        var s = Scrubber()
        let t0 = Date()
        _ = s.move(by: 40, current: 60, duration: 200)
        _ = s.commit(now: t0)
        XCTAssertTrue(s.accept(reported: 61, now: t0.addingTimeInterval(3.5)))
    }

    func testTopicChannelShowsAsTheArtist() {
        XCTAssertEqual(AlbumMatch.cleanArtist("Billie Eilish - Topic"), "Billie Eilish")
        XCTAssertEqual(AlbumMatch.cleanArtist("Bad Bunny"), "Bad Bunny")
    }
}

// MARK: Inspired by

func makeSong(_ title: String, artist: String = "Some Artist") -> InspiredSong {
    InspiredSong(title: title, artist: artist, year: 2001, album: nil, artworkUrl: nil)
}

@MainActor
final class InspiredTests: XCTestCase {
    func makeModel() -> (AppModel, FakeAPI) {
        let api = FakeAPI()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-insp-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-insp-\(UUID().uuidString)")!)
        Haptics.enabled = false
        let model = AppModel(api: api, settings: settings, store: LocalStore(url: url))
        model.inspired.albumWait = .zero
        return (model, api)
    }

    /// Waits (up to two seconds) for async work on the main actor to settle.
    func eventually(_ condition: @escaping () -> Bool) async {
        var tries = 0
        while tries < 100, !condition() {
            tries += 1
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func playlist(_ titles: [String], seed: String = "Bye Bye Bye") -> InspiredPlaylist {
        InspiredPlaylist(seed: .init(title: seed, artist: "NSYNC"), name: "Y2K Pop", brief: "Create a pop playlist…", songs: titles.map { makeSong($0) })
    }

    func testDecodesInspiredPlaylistFromServer() throws {
        let json = """
        {"seed":{"title":"Bye Bye Bye","artist":"NSYNC"},"name":"Y2K Breakup Pop","brief":"Create a pop playlist inspired by NSYNC's…",
         "songs":[{"title":"Larger Than Life","artist":"Backstreet Boys","year":1999,"album":"Millennium","artworkUrl":"https://is1-ssl.mzstatic.com/x/600x600bb.jpg"},
                  {"title":"Say My Name","artist":"Destiny's Child","year":null,"album":null,"artworkUrl":null}]}
        """
        let p = try JSONDecoder().decode(InspiredPlaylist.self, from: Data(json.utf8))
        XCTAssertEqual(p.songs.count, 2)
        XCTAssertEqual(p.songs[0].album, "Millennium")
        XCTAssertNil(p.songs[1].year)
        let play = try JSONDecoder().decode(InspiredPlay.self, from: Data("""
        {"picks":[{"track":{"videoId":"abcdefghijk","title":"Say My Name","channel":"Destiny's Child","thumbnailUrl":null,"durationSeconds":240},"scorecard":null}],
         "missing":[{"title":"Larger Than Life","artist":"Backstreet Boys"}]}
        """.utf8))
        XCTAssertEqual(play.picks.first?.track.title, "Say My Name")
        XCTAssertEqual(play.missing.first?.artist, "Backstreet Boys")
    }

    func testSeedPrefersAppleNamesOverTheVideoTitle() {
        let pick = Pick(track: Track(videoId: "aaaaaaaaaaa", title: "NSYNC - Bye Bye Bye (Official Video)", channel: "NSYNCVEVO", thumbnailUrl: nil, durationSeconds: 200), scorecard: nil)
        XCTAssertEqual(InspiredModel.seed(for: pick, album: nil).title, "Bye Bye Bye")
        XCTAssertEqual(InspiredModel.seed(for: pick, album: nil).artist, "NSYNC")
        let album = AlbumInfo(title: "Bye Bye Bye", artist: "*NSYNC", album: "No Strings Attached", artworkURL: nil)
        XCTAssertEqual(InspiredModel.seed(for: pick, album: album).artist, "*NSYNC")
    }

    func testFetchesOnlyWhileVisibleAndFollowsTheSong() async {
        let (model, api) = makeModel()
        api.nextInspired = playlist(["Larger Than Life", "Say My Name"])
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(api.inspiredCalls.isEmpty, "No AI call for a list nobody sees")
        model.inspired.visible = true
        await eventually { model.inspired.playlist != nil }
        XCTAssertEqual(api.inspiredCalls.count, 1)
        XCTAssertEqual(api.inspiredCalls.first?.title, "Song aaaaaaaaaaa")
        XCTAssertEqual(model.inspired.playlist?.songs.count, 2)

        // Another song: a new playlist for it.
        model.play([makePick("bbbbbbbbbbb", score: nil)], at: 0, mode: .sequential, query: nil)
        await eventually { api.inspiredCalls.count == 2 }
        XCTAssertEqual(api.inspiredCalls.last?.title, "Song bbbbbbbbbbb")
    }

    func testASongPlayedAgainUsesTheListSavedOnTheDevice() async {
        let (model, api) = makeModel()
        model.inspired.visible = true
        api.nextInspired = playlist(["Larger Than Life", "Say My Name"])
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        await eventually { model.inspired.playlist?.songs.first?.title == "Larger Than Life" }
        XCTAssertEqual(api.inspiredCalls.count, 1)

        // Another song: the old list goes at once, and a new one comes for it.
        api.nextInspired = playlist(["Genie in a Bottle"], seed: "Other")
        model.play([makePick("bbbbbbbbbbb", score: nil)], at: 0, mode: .sequential, query: nil)
        XCTAssertNotEqual(model.inspired.playlist?.songs.first?.title, "Larger Than Life", "No stale list under the new song")
        await eventually { model.inspired.playlist?.songs.first?.title == "Genie in a Bottle" }
        XCTAssertEqual(api.inspiredCalls.count, 2)

        // The first song again: the same list, straight from the device.
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        await eventually { model.inspired.playlist?.songs.first?.title == "Larger Than Life" }
        XCTAssertEqual(model.inspired.playlist?.songs.map(\.title), ["Larger Than Life", "Say My Name"])
        XCTAssertEqual(api.inspiredCalls.count, 2, "No new call for a song already seen")
    }

    func testRepeatThisSongTurnsOffWhenAnotherSongStarts() {
        let (model, _) = makeModel()
        XCTAssertFalse(model.player.toggleRepeatOne(), "Nothing playing: nothing to repeat")
        model.play([makePick("aaaaaaaaaaa", score: nil), makePick("bbbbbbbbbbb", score: nil)], at: 0, mode: .sequential, query: nil)
        XCTAssertTrue(model.player.toggleRepeatOne())
        XCTAssertTrue(model.player.repeatOne)
        XCTAssertFalse(model.player.toggleRepeatOne())
        model.player.toggleRepeatOne()
        model.player.next()
        XCTAssertEqual(model.player.current?.id, "bbbbbbbbbbb")
        XCTAssertFalse(model.player.repeatOne, "Repeat is for the song it was turned on for")
    }

    func testTappingASongPlaysItAndKeepsTheList() async {
        let (model, api) = makeModel()
        api.nextInspired = playlist(["One", "Two", "Three", "Four", "Five"])
        api.inspiredVideos = [
            "Two": makePick("22222222222", score: nil),
            "Three": makePick("33333333333", score: nil),
            "Four": makePick("44444444444", score: nil),
            "Five": makePick("55555555555", score: nil),
        ]
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        model.inspired.visible = true
        await eventually { model.inspired.playlist != nil }

        model.inspired.play(at: 1)
        await eventually { model.player.current?.id == "22222222222" }
        XCTAssertEqual(api.playInspiredCalls.first, ["Two", "Three", "Four"])
        XCTAssertEqual(model.player.queue.allIds, ["22222222222", "33333333333", "44444444444"])
        XCTAssertEqual(model.inspired.playingIndex, 1)
        XCTAssertEqual(api.inspiredCalls.count, 1, "Playing from the list keeps the list")

        // Near the end of what is queued, the next song is looked up and added.
        model.player.next()
        model.player.next()
        await eventually { model.player.queue.allIds.count == 4 }
        XCTAssertEqual(model.inspired.playingIndex, 3)
        XCTAssertEqual(api.playInspiredCalls.last, ["Five"])
        XCTAssertEqual(model.player.queue.allIds.last, "55555555555")
        XCTAssertEqual(api.inspiredCalls.count, 1)
    }

    func testSongWithoutAVideoIsMarkedAndSkipped() async {
        let (model, api) = makeModel()
        api.nextInspired = playlist(["One", "Two"])
        api.inspiredVideos = ["Two": makePick("22222222222", score: nil)]
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        model.inspired.visible = true
        await eventually { model.inspired.playlist != nil }
        model.inspired.play(at: 0)
        await eventually { model.player.current?.id == "22222222222" }
        XCTAssertEqual(model.inspired.unavailable, [0])
        XCTAssertEqual(model.inspired.playingIndex, 1)
    }
}

// MARK: Album colours

final class AlbumPaletteTests: XCTestCase {
    func testBlueCoverGivesBlueGlow() {
        // Mostly sky blue with a little warm skin tone, like a portrait against the sky.
        let pixels = Array(repeating: (0.15, 0.35, 0.85), count: 400) + Array(repeating: (0.85, 0.6, 0.45), count: 120) + Array(repeating: (0.05, 0.05, 0.05), count: 56)
        let p = AlbumPalette.from(pixels: pixels)
        XCTAssertFalse(p.isMonochrome)
        XCTAssertEqual(p.primary.h, 0.62, accuracy: 0.04, "Blue leads")
        XCTAssertEqual(p.secondary.h, 0.06, accuracy: 0.05, "The warm tone is second")
    }

    func testBlackAndWhiteCoverStaysGrey() {
        let pixels = (0..<576).map { i -> (Double, Double, Double) in let v = Double(i % 10) / 10; return (v, v, v) }
        let p = AlbumPalette.from(pixels: pixels)
        XCTAssertTrue(p.isMonochrome)
        XCTAssertLessThan(p.primary.s, 0.05)
    }

    func testRedsEitherSideOfZeroAverageToRed() {
        let pixels = Array(repeating: (0.9, 0.1, 0.15), count: 200) + Array(repeating: (0.9, 0.15, 0.1), count: 200)
        let h = AlbumPalette.from(pixels: pixels).primary.h
        XCTAssertTrue(h < 0.04 || h > 0.96, "got \(h)")
    }

    func testOneColourCoverStillHasThreeGlows() {
        let p = AlbumPalette.from(pixels: Array(repeating: (0.2, 0.7, 0.3), count: 300))
        XCTAssertNotEqual(p.primary, p.secondary)
        XCTAssertNotEqual(p.secondary, p.tertiary)
    }
}

@MainActor
final class InspiredContinueTests: XCTestCase {
    func testWhenTheQueueEndsThePlaylistCarriesOn() async {
        let api = FakeAPI()
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-cont-\(UUID().uuidString)")!)
        Haptics.enabled = false
        let model = AppModel(api: api, settings: settings, store: LocalStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("musie-cont-\(UUID().uuidString).json")))
        model.inspired.albumWait = .zero
        api.nextInspired = InspiredPlaylist(seed: .init(title: "Song aaaaaaaaaaa", artist: "Artist"), name: "Mix", brief: "", songs: [makeSong("One"), makeSong("Two")])
        api.inspiredVideos = ["One": makePick("11111111111", score: nil), "Two": makePick("22222222222", score: nil)]
        model.play([makePick("aaaaaaaaaaa", score: nil)], at: 0, mode: .sequential, query: nil)
        model.inspired.visible = true
        for _ in 0..<100 where model.inspired.playlist == nil { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.inspired.nextSong?.title, "One", "Up next shows the playlist's first song")
        model.player.next() // the queue had nothing after this song
        for _ in 0..<100 where model.player.current?.id != "11111111111" { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.player.current?.id, "11111111111")
        XCTAssertEqual(model.inspired.nextSong?.title, "Two")
    }
}

@MainActor
final class LikedSongsTests: XCTestCase {
    func testUnlikedSongFadesOutUnlessLikedAgainInTime() async {
        let api = FakeAPI()
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-like-\(UUID().uuidString)")!)
        Haptics.enabled = false
        let model = AppModel(api: api, settings: settings, store: LocalStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("musie-like-\(UUID().uuidString).json")))
        let a = makePick("aaaaaaaaaaa", score: nil), b = makePick("bbbbbbbbbbb", score: nil)
        model.toggleLike(a)
        model.toggleLike(b)
        api.likeItems = model.likes
        model.openLiked()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.rows(for: .liked).count, 2)

        model.unlikeFadeDelay = .milliseconds(300)
        model.rows(for: .liked).first { $0.id == a.id }?.trailingAction?()
        XCTAssertFalse(model.likedIds.contains(a.id), "Unliked")
        let rows = model.rows(for: .liked)
        XCTAssertEqual(rows.count, 2, "The row stays a moment, so a second tap can undo it")
        XCTAssertEqual(rows.first { $0.id == a.id }?.trailing, .heartOutline)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(api.liked.last?.0, false, "The server hears about it")

        rows.first { $0.id == a.id }?.trailingAction?()
        XCTAssertTrue(model.likedIds.contains(a.id), "A second tap likes it again")
        XCTAssertEqual(model.rows(for: .liked).first { $0.id == a.id }?.trailing, .heart)

        // Re-liked in time: it stays after the fade delay.
        try? await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(model.rows(for: .liked).count, 2)

        // Unlike and leave it: it fades out of the list.
        model.rows(for: .liked).first { $0.id == b.id }?.trailingAction?()
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.rows(for: .liked).map(\.id), [a.id], "Gone once the fade delay passes")

        // And it stays gone after reopening.
        api.likeItems = model.likes
        model.menu()
        model.openLiked()
        XCTAssertEqual(model.rows(for: .liked).map(\.id), [a.id])
    }
}


final class ArtistSearchTests: XCTestCase {
    func pick(_ title: String, _ channel: String) -> Pick {
        Pick(track: Track(videoId: UUID().uuidString, title: title, channel: channel, thumbnailUrl: nil, durationSeconds: 200), scorecard: nil)
    }

    var bieber: [Pick] {
        [pick("Justin Bieber - Hold On (Official Video)", "JustinBieberVEVO"),
         pick("Somebody to Love", "Justin Bieber - Topic"),
         pick("YUKON", "JustinBieberVEVO"),
         pick("Justin Bieber - As Long As You Love Me ft. Big Sean", "JustinBieberVEVO")]
    }

    func testAnArtistsNameIsAnArtistSearch() {
        XCTAssertTrue(AlbumMatch.isArtistSearch("Justin bieber", picks: bieber))
        XCTAssertTrue(AlbumMatch.isArtistSearch("bieber", picks: bieber))
    }

    func testASongIsNotAnArtistSearch() {
        XCTAssertFalse(AlbumMatch.isArtistSearch("hold on justin bieber", picks: bieber))
        XCTAssertFalse(AlbumMatch.isArtistSearch("yukon", picks: bieber))
        XCTAssertFalse(AlbumMatch.isArtistSearch("songs for a rainy night", picks: bieber))
    }
}

// MARK: Identify Song (Shazam)

@MainActor
final class FakeIdentifier: SongIdentifying {
    var result: Result<IdentifiedSong, Error> = .failure(IdentifyError.noMatch)
    var hold = false
    var cancelled = 0
    func identify() async throws -> IdentifiedSong {
        while hold { try await Task.sleep(for: .milliseconds(10)) }
        return try result.get()
    }
    func cancel() { cancelled += 1; hold = false }
}

@MainActor
final class IdentifySongTests: XCTestCase {
    let song = IdentifiedSong(title: "Blinding Lights", artist: "The Weeknd", artworkURL: nil, appleMusicURL: URL(string: "https://music.apple.com/x"), identifiedAt: Date())

    func makeModel() -> (AppModel, FakeAPI, FakeIdentifier) {
        let api = FakeAPI()
        let ident = FakeIdentifier()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-id-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-id-\(UUID().uuidString)")!)
        Haptics.enabled = false
        return (AppModel(api: api, settings: settings, store: LocalStore(url: url), identifier: ident), api, ident)
    }

    func settle(_ model: AppModel) async {
        for _ in 0..<50 where model.identifyState == .listening || model.busy != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testMainMenuOffersIdentifySong() {
        let (model, _, _) = makeModel()
        let ids = model.rows(for: .main).map(\.id)
        XCTAssertEqual(ids.firstIndex(of: "identify"), ids.firstIndex(of: "podcasts").map { $0 + 1 })
    }

    func testMatchShowsSongRemembersItAndPlaysIt() async {
        let (model, api, ident) = makeModel()
        ident.result = .success(song)
        api.nextSongs = [makePick("aaaaaaaaaaa", score: 90)]
        model.activate(model.rows(for: .main).firstIndex { $0.id == "identify" }!)
        XCTAssertEqual(model.screen, .identify)
        await settle(model)
        XCTAssertEqual(model.identifyState, .matched(song))
        XCTAssertEqual(model.rows(for: .identify).map(\.id), ["play-match", "again", "apple"])
        XCTAssertEqual(model.local.identified.first?.title, "Blinding Lights")
        model.activate(0)
        await settle(model)
        XCTAssertEqual(api.songCalls.last, "The Weeknd Blinding Lights")
        XCTAssertEqual(model.screen, .nowPlaying)
        XCTAssertEqual(model.player.current?.id, "aaaaaaaaaaa")
    }

    func testNoMatchOffersToTryAgain() async {
        let (model, _, _) = makeModel()
        model.openIdentify()
        await settle(model)
        XCTAssertEqual(model.identifyState, .failed("Couldn't recognise that song"))
        XCTAssertEqual(model.rows(for: .identify).first?.id, "listen")
    }

    func testMenuStopsListening() async {
        let (model, _, ident) = makeModel()
        ident.hold = true
        model.openIdentify()
        XCTAssertEqual(model.rows(for: .identify).first?.id, "listening")
        model.menu()
        XCTAssertEqual(model.screen, .main)
        XCTAssertEqual(ident.cancelled, 1)
        XCTAssertEqual(model.identifyState, .idle)
    }

    func testOldSavedStateStillLoads() throws {
        let old = try JSONEncoder().encode(LocalState(recentSearches: ["sour"]))
        var json = try JSONSerialization.jsonObject(with: old) as! [String: Any]
        json.removeValue(forKey: "identifiedSongs")
        let state = try JSONDecoder().decode(LocalState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(state.recentSearches, ["sour"])
        XCTAssertEqual(state.identified, [])
    }

    func testIdentifiedListKeepsOneEntryPerSong() {
        var state = LocalState()
        state.remember(identified: song)
        state.remember(identified: song)
        XCTAssertEqual(state.identified.count, 1)
    }
}

// MARK: Autocomplete

struct FakeSuggest: Suggesting {
    var answer: [String]
    func suggestions(for text: String) async throws -> [String] { answer }
}

final class AutocompleteTests: XCTestCase {
    func testCleanKeepsArtistsAndSongsFixesCaseAndDropsTalk() {
        let raw = ["billie eilish", "billie eilish songs", "billie eilish karaoke", "billie eilish interview", "Billie Eilish", "billie eilish bad guy", "billie eilish ocean eyes", "billie eilish lovely"]
        XCTAssertEqual(Autocomplete.clean(raw, typed: "bilie eil"), ["Billie Eilish", "Billie Eilish Songs", "Billie Eilish Bad Guy", "Billie Eilish Ocean Eyes"])
    }

    func testCleanDropsWhatWasTyped() {
        XCTAssertEqual(Autocomplete.clean(["bad bunny", "bad bunny dtmf"], typed: "Bad  Bunny"), ["Bad Bunny Dtmf"])
    }

    func testParseReadsTheSuggestAnswer() {
        let data = Data(#"["bad bun",["bad bunny","bad bunny dtmf"],[],{}]"#.utf8)
        XCTAssertEqual(Autocomplete.parse(data), ["bad bunny", "bad bunny dtmf"])
        XCTAssertEqual(Autocomplete.parse(Data("nope".utf8)), [])
    }

    @MainActor
    func testSuggestionsShowUnderTheFieldAndPickingOneSearches() async throws {
        let api = FakeAPI()
        api.nextSongs = [makePick("aaaaaaaaaaa", score: 90)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-ac-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-ac-\(UUID().uuidString)")!)
        Haptics.enabled = false
        let model = AppModel(api: api, settings: settings, store: LocalStore(url: url), suggester: FakeSuggest(answer: ["Billie Eilish"]))
        model.push(.search)
        model.text = "bilie"
        for _ in 0..<50 where model.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.rows(for: .search).dropFirst().first?.title, "Billie Eilish")
        model.activate(1)
        XCTAssertEqual(model.text, "Billie Eilish")
        XCTAssertTrue(model.suggestions.isEmpty)
        for _ in 0..<50 where api.songCalls.last != "Billie Eilish" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(api.songCalls.last, "Billie Eilish")
    }
}

// MARK: Friends and widgets

final class FriendsTests: XCTestCase {
    func testFriendCodesReadAnyWay() {
        XCTAssertEqual(FriendCode.normalize("k7q-4f2"), "K7Q4F2")
        XCTAssertEqual(FriendCode.display("k7q4f2"), "K7Q-4F2")
        XCTAssertTrue(FriendCode.isComplete(" K7Q 4F2 "))
        XCTAssertFalse(FriendCode.isComplete("K7Q4"))
    }

    func testMusieLinksRoundTrip() {
        let add = MusieLink.add(code: "k7q-4f2")
        XCTAssertEqual(add.url.absoluteString, "musie://add/K7Q4F2")
        XCTAssertEqual(MusieLink(url: add.url), .add(code: "K7Q4F2"))
        let play = MusieLink.play(videoId: "dQw4w9WgXcQ", title: "Retrograde & Co", artist: "James Blake", artwork: nil)
        XCTAssertEqual(MusieLink(url: play.url), play)
        XCTAssertEqual(MusieLink(url: URL(string: "musie://friends")!), .friends)
        XCTAssertNil(MusieLink(url: URL(string: "https://example.com")!))
        XCTAssertNil(MusieLink(url: URL(string: "musie://add/123")!))
    }

    func testFriendCallsGoToTheFriendsFunction() async throws {
        let api = HTTPMusieAPI(baseURL: URL(string: "https://x.supabase.co/functions/v1/musie-api")!, tokens: MemoryTokens())
        let friends = try await api.makeRequest("GET", "/friends", body: nil, token: "tok")
        XCTAssertEqual(friends.url?.absoluteString, "https://x.supabase.co/functions/v1/musie-friends/friends")
        let search = try await api.makeRequest("POST", "/search", body: ["query": "x"], token: "tok")
        XCTAssertEqual(search.url?.absoluteString, "https://x.supabase.co/functions/v1/musie-api/search")
    }

    @MainActor
    func testFriendLine() {
        let song = FriendNowPlaying(videoId: "dQw4w9WgXcQ", title: "Retrograde", artist: "James Blake", artworkUrl: nil, playing: true, duration: 200)
        let live = FriendSnapshot(id: "a", name: "Maya", nowPlaying: song, updatedAt: Date().timeIntervalSince1970, live: true)
        XCTAssertEqual(AppModel.friendLine(live), "Listening now · Retrograde · James Blake")
        let none = FriendSnapshot(id: "b", name: nil, nowPlaying: nil, updatedAt: nil, live: false)
        XCTAssertEqual(none.displayName, "Friend")
        XCTAssertEqual(AppModel.friendLine(none), "Nothing played yet")
    }
}

final class FakePodcasts: PodcastDirectory, @unchecked Sendable {
    var top: [PodcastShow] = []
    var episodesByShow: [Int: [PodcastEpisode]] = [:]
    var searched: [String] = []
    func topShows() async throws -> [PodcastShow] { top }
    func search(_ term: String) async throws -> [PodcastShow] { searched.append(term); return top.filter { $0.name.localizedCaseInsensitiveContains(term) } }
    func episodes(of show: PodcastShow) async throws -> [PodcastEpisode] { episodesByShow[show.id] ?? [] }
}

@MainActor
final class PodcastTests: XCTestCase {
    let show = PodcastShow(id: 42, name: "Night Signal", artist: "Studio Nine", artworkURL: nil, genre: "Music")

    func makeModel() -> (AppModel, FakePodcasts, PodcastLibrary) {
        let pods = FakePodcasts()
        pods.top = [show, PodcastShow(id: 7, name: "Morning Brief", artist: "News Desk", artworkURL: nil, genre: "News")]
        pods.episodesByShow[42] = [PodcastEpisode(id: 1, showId: 42, title: "The record that saved a city", showName: "Night Signal",
                                                  audioURL: "https://example.com/1.mp3", artworkURL: nil, releaseDate: nil, duration: 2880, summary: nil)]
        let library = PodcastLibrary(defaults: UserDefaults(suiteName: "musie-pod-\(UUID().uuidString)")!)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-pod-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-pod-s-\(UUID().uuidString)")!)
        Haptics.enabled = false
        let model = AppModel(api: FakeAPI(), settings: settings, store: LocalStore(url: url), podcasts: pods, podcastLibrary: library)
        return (model, pods, library)
    }

    func eventually(_ condition: @escaping () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testMenuOrderLikedHistoryPodcasts() {
        let (model, _, _) = makeModel()
        let ids = model.rows(for: .main).map(\.id)
        let liked = try! XCTUnwrap(ids.firstIndex(of: "liked"))
        XCTAssertEqual(Array(ids[liked...].prefix(3)), ["liked", "history", "podcasts"])
    }

    func testTopShowsThenAShowsEpisodesAndFollow() async {
        let (model, _, library) = makeModel()
        model.openPodcasts()
        await eventually { !model.podcastTop.isEmpty }
        XCTAssertEqual(model.rows(for: .podcasts).map(\.id), ["pod-top", "pod-mine", "pod-search"])
        model.activate(0)
        XCTAssertEqual(model.screen, .podcastTop)
        XCTAssertEqual(model.rows(for: .podcastTop).first?.subtitle, "#1 · Studio Nine")
        model.activate(0)
        XCTAssertEqual(model.screen, .podcastShow(show))
        await eventually { model.podcastEpisodes[42] != nil }
        let rows = model.rows(for: .podcastShow(show))
        XCTAssertEqual(rows.map(\.id), ["follow", "ep-1"])
        XCTAssertEqual(rows[1].subtitle, "48 min")
        model.activate(0)
        XCTAssertTrue(model.isFollowing(show))
        XCTAssertEqual(library.followed.map(\.id), [42])
        XCTAssertEqual(model.rows(for: .myShows).map(\.id), ["show-42"])
    }

    func testCentreButtonFollowsTheShowPlaying() {
        let (model, _, library) = makeModel()
        let e = PodcastEpisode(id: 1, showId: 42, title: "Ep", showName: "Night Signal", audioURL: "https://cdn.example.com/1.mp3", artworkURL: nil, releaseDate: nil, duration: 600, summary: nil)
        model.playEpisode(e)
        XCTAssertEqual(model.screen, .podcastEpisode)
        XCTAssertFalse(model.followingShowPlaying)
        model.select()
        XCTAssertTrue(model.followingShowPlaying)
        XCTAssertEqual(library.followed.map(\.id), [42])
        XCTAssertEqual(model.rows(for: .myShows).map(\.id), ["show-42"])
        model.select()
        XCTAssertFalse(model.followingShowPlaying)
        XCTAssertTrue(library.followed.isEmpty)
    }

    func testSearchPodcastsListsMatches() async {
        let (model, pods, _) = makeModel()
        model.push(.podcastSearch)
        model.text = "morning"
        model.submitText()
        await eventually { model.podcastResults != nil }
        XCTAssertEqual(pods.searched, ["morning"])
        XCTAssertEqual(model.rows(for: .podcastSearch).map(\.id), ["field", "show-7"])
    }

    func testProgressText() {
        let library = PodcastLibrary(defaults: UserDefaults(suiteName: "musie-pod-\(UUID().uuidString)")!)
        let e = PodcastEpisode(id: 9, showId: 1, title: "t", showName: "s", audioURL: "https://x/y.mp3", artworkURL: nil, releaseDate: nil, duration: 600, summary: nil)
        XCTAssertNil(library.progressText(e))
        library.setPosition(300, of: 9)
        XCTAssertEqual(library.progressText(e), "5 min left")
        library.setFinished(true, 9)
        XCTAssertEqual(library.progressText(e), "Played")
    }

    func testParsesAppleAnswers() throws {
        let chart = #"{"feed":{"results":[{"id":"1200361736","name":"The Daily","artistName":"The New York Times","artworkUrl100":"https://is1.mzstatic.com/a/100x100bb.png","genres":[{"name":"Daily News"},{"name":"Podcasts"}]}]}}"#
        let shows = try ApplePodcasts.parseTopChart(Data(chart.utf8))
        XCTAssertEqual(shows.first?.id, 1200361736)
        XCTAssertEqual(shows.first?.artworkURL, "https://is1.mzstatic.com/a/600x600bb.png")
        XCTAssertEqual(shows.first?.genre, "Daily News")

        let lookup = #"{"results":[{"wrapperType":"track","kind":"podcast","collectionId":1200361736,"collectionName":"The Daily"},{"wrapperType":"podcastEpisode","trackId":5,"collectionName":"The Daily","trackName":"Episode five","episodeUrl":"https://cdn.example.com/5.mp3","releaseDate":"2026-12-01T10:00:00Z","trackTimeMillis":1500000}]}"#
        let episodes = try ApplePodcasts.parseEpisodes(Data(lookup.utf8), show: shows[0])
        XCTAssertEqual(episodes.map(\.id), [5])
        XCTAssertEqual(episodes.first?.duration, 1500)
        XCTAssertNotNil(episodes.first?.releaseDate)
    }
}

@MainActor
final class ProfileTests: XCTestCase {
    func makeModel() -> (AppModel, FakeAPI) {
        let api = FakeAPI()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musie-prof-\(UUID().uuidString).json")
        let settings = Settings(defaults: UserDefaults(suiteName: "musie-prof-\(UUID().uuidString)")!)
        Haptics.enabled = false
        return (AppModel(api: api, settings: settings, store: LocalStore(url: url)), api)
    }

    func eventually(_ condition: @escaping () -> Bool) async {
        var tries = 0
        while tries < 100, !condition() {
            tries += 1
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func picture(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.orange.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testAnyPhotoBecomesASmallSquare() throws {
        let data = try XCTUnwrap(AvatarCache.squareJPEG(picture(CGSize(width: 1200, height: 800))))
        let image = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(image.size.width * image.scale, AvatarCache.side)
        XCTAssertEqual(image.size.height * image.scale, AvatarCache.side)
        XCTAssertLessThan(data.count, 60_000)
    }

    func testChoosingAPhotoSendsItToFriends() async {
        let (model, api) = makeModel()
        model.setPhoto(picture(CGSize(width: 600, height: 900)))
        XCTAssertNotNil(model.myPhoto)
        await eventually { model.friendProfile?.avatarAt != nil && model.busy == nil }
        XCTAssertEqual(api.avatarUploads.count, 1)
        XCTAssertNotNil(api.avatarUploads.first ?? nil)
        XCTAssertEqual(model.friendProfile?.avatarAt, 1_800_000_000)

        model.setPhoto(nil)
        await eventually { api.avatarUploads.count == 2 && model.busy == nil }
        XCTAssertNil(model.myPhoto)
        XCTAssertNil(api.avatarUploads.last ?? Data())
    }

    func testFriendsMenuOffersMusicProfile() {
        let (model, _) = makeModel()
        model.openFriends()
        XCTAssertEqual(model.rows(for: .friends).map(\.id).prefix(3), ["share", "profile", "add"])
        let ids = model.rows(for: .profile).map(\.id)
        XCTAssertEqual(ids.first, "choose")
        XCTAssertTrue(ids.contains("cover"))
        XCTAssertTrue(ids.contains("name"))
        XCTAssertFalse(ids.contains("remove"))
        XCTAssertEqual(model.rows(for: .profileCovers).map(\.id), ["none"])
    }

    func testFriendRowsCarryTheirPhoto() throws {
        let json = #"{"id":"a","name":"Maya","nowPlaying":null,"updatedAt":null,"live":false,"avatarAt":1800000000}"#
        let friend = try JSONDecoder().decode(FriendSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(friend.avatarAt, 1_800_000_000)
        XCTAssertEqual(AvatarCache.fileName(for: friend), "avatar-a-1800000000.jpg")
        let old = try JSONDecoder().decode(FriendSnapshot.self, from: Data(#"{"id":"b","name":null,"nowPlaying":null,"updatedAt":null,"live":false}"#.utf8))
        XCTAssertNil(AvatarCache.fileName(for: old))
    }

    func testPlaylistUpNextIsOnlyThePlaylistInListOrder() {
        let picks = ["aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc"].map { Pick(track: Track(videoId: $0, title: $0, channel: "x", thumbnailUrl: nil, durationSeconds: nil), scorecard: nil) }
        var q = PlayQueue()
        q.load(picks, startAt: 0, mode: .sequential, query: nil, playlist: "Your Mix")
        XCTAssertEqual(q.playlist, "Your Mix")
        XCTAssertEqual(q.playlistAhead.map(\.id), ["bbbbbbbbbbb", "ccccccccccc"])
        XCTAssertEqual(q.upNext(threshold: 0)?.id, "bbbbbbbbbbb")
        q.start(at: 2)
        XCTAssertTrue(q.playlistAhead.isEmpty)
        XCTAssertEqual(q.playlistSongs.map(\.id), picks.map(\.id), "On the last song the whole playlist is still listed")
        XCTAssertEqual(q.currentIndex, 2)
        XCTAssertEqual(q.nextDecision(threshold: 0), .end)
        var plain = PlayQueue()
        plain.load(picks, startAt: 0, mode: .sequential, query: nil)
        XCTAssertNil(plain.playlist)
        XCTAssertTrue(plain.playlistAhead.isEmpty)
        XCTAssertTrue(plain.playlistSongs.isEmpty)
    }

    func testAppGroupIsReadFromAResignedProvisioningProfile() {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>
        <key>com.apple.security.application-groups</key>
        <array><string>group.other.thing</string><string>group.app.musie.player.ABCDE12345</string></array>
        </dict></dict></plist>
        """
        // A profile is a signed blob around the plist.
        let profile = Data([0x30, 0x82, 0x01]) + Data(plist.utf8) + Data([0x00, 0xA0])
        XCTAssertEqual(MusieShared.appGroup(inProvisioningProfile: profile), "group.app.musie.player.ABCDE12345")
        XCTAssertNil(MusieShared.appGroup(inProvisioningProfile: Data("no plist".utf8)))
    }
}
