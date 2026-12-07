import Foundation

// Podcasts come straight from Apple: the Apple Podcasts top chart and the iTunes Search API,
// which are public and need no key.

struct PodcastShow: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let artist: String
    let artworkURL: String?
    let genre: String?

    var artwork: URL? { artworkURL.flatMap(URL.init(string:)) }
}

struct PodcastEpisode: Codable, Hashable, Identifiable {
    let id: Int
    let showId: Int
    let title: String
    let showName: String
    let audioURL: String
    let artworkURL: String?
    let releaseDate: Date?
    /// Length in seconds, when Apple gives it.
    let duration: Double?
    let summary: String?

    var artwork: URL? { artworkURL.flatMap(URL.init(string:)) }
}

protocol PodcastDirectory {
    func topShows() async throws -> [PodcastShow]
    func search(_ term: String) async throws -> [PodcastShow]
    func episodes(of show: PodcastShow) async throws -> [PodcastEpisode]
}

struct ApplePodcasts: PodcastDirectory {
    var session: URLSession = .shared
    /// Two-letter store country, e.g. "us".
    var country: String = (Locale.current.region?.identifier ?? "US").lowercased()

    func topShows() async throws -> [PodcastShow] {
        let url = URL(string: "https://rss.applemarketingtools.com/api/v2/\(country)/podcasts/top/50/podcasts.json")!
        let data = try await fetch(url)
        return try Self.parseTopChart(data)
    }

    func search(_ term: String) async throws -> [PodcastShow] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "limit", value: "25"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "term", value: term),
        ]
        return try Self.parseShows(try await fetch(c.url!))
    }

    func episodes(of show: PodcastShow) async throws -> [PodcastEpisode] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [
            URLQueryItem(name: "id", value: String(show.id)),
            URLQueryItem(name: "entity", value: "podcastEpisode"),
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "country", value: country),
        ]
        return try Self.parseEpisodes(try await fetch(c.url!), show: show)
    }

    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: Parsing (static so tests can feed it saved answers)

    static func parseTopChart(_ data: Data) throws -> [PodcastShow] {
        struct Feed: Decodable {
            struct Inner: Decodable { let results: [Item] }
            struct Item: Decodable {
                let id: String
                let name: String
                let artistName: String?
                let artworkUrl100: String?
                let genres: [Genre]?
            }
            struct Genre: Decodable { let name: String }
            let feed: Inner
        }
        return try JSONDecoder().decode(Feed.self, from: data).feed.results.compactMap { item in
            guard let id = Int(item.id) else { return nil }
            return PodcastShow(id: id, name: item.name, artist: item.artistName ?? "",
                               artworkURL: item.artworkUrl100.map(bigArtwork), genre: item.genres?.first { $0.name != "Podcasts" }?.name)
        }
    }

    private struct Lookup: Decodable {
        struct Item: Decodable {
            let wrapperType: String?
            let kind: String?
            let collectionId: Int?
            let trackId: Int?
            let collectionName: String?
            let trackName: String?
            let artistName: String?
            let artworkUrl600: String?
            let artworkUrl160: String?
            let artworkUrl100: String?
            let primaryGenreName: String?
            let episodeUrl: String?
            let releaseDate: String?
            let trackTimeMillis: Double?
            let description: String?
        }
        let results: [Item]
    }

    static func parseShows(_ data: Data) throws -> [PodcastShow] {
        try JSONDecoder().decode(Lookup.self, from: data).results.compactMap { item in
            guard let id = item.collectionId, let name = item.collectionName ?? item.trackName else { return nil }
            return PodcastShow(id: id, name: name, artist: item.artistName ?? "",
                               artworkURL: item.artworkUrl600 ?? item.artworkUrl100.map(bigArtwork), genre: item.primaryGenreName)
        }
    }

    static func parseEpisodes(_ data: Data, show: PodcastShow) throws -> [PodcastEpisode] {
        let iso = ISO8601DateFormatter()
        return try JSONDecoder().decode(Lookup.self, from: data).results.compactMap { item in
            guard item.wrapperType == "podcastEpisode", let id = item.trackId, let audio = item.episodeUrl,
                  let title = item.trackName else { return nil }
            return PodcastEpisode(id: id, showId: show.id, title: title, showName: item.collectionName ?? show.name,
                                  audioURL: audio, artworkURL: item.artworkUrl600 ?? item.artworkUrl160 ?? show.artworkURL,
                                  releaseDate: item.releaseDate.flatMap { iso.date(from: $0) },
                                  duration: item.trackTimeMillis.map { $0 / 1000 }, summary: item.description)
        }
    }

    /// Apple's artwork links name their size; ask for a sharper one.
    static func bigArtwork(_ url: String) -> String {
        url.replacingOccurrences(of: "100x100", with: "600x600")
    }
}

/// Shows you follow and how far you got in each episode, kept on the phone.
final class PodcastLibrary {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var followed: [PodcastShow] {
        get { defaults.data(forKey: "podcasts.followed").flatMap { try? JSONDecoder().decode([PodcastShow].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "podcasts.followed") }
    }

    /// The episode last played, so Podcasts can offer to carry on.
    var lastEpisode: PodcastEpisode? {
        get { defaults.data(forKey: "podcasts.last").flatMap { try? JSONDecoder().decode(PodcastEpisode.self, from: $0) } }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "podcasts.last") }
    }

    var rate: Float {
        get { let r = defaults.float(forKey: "podcasts.rate"); return r > 0 ? r : 1 }
        set { defaults.set(newValue, forKey: "podcasts.rate") }
    }

    func position(of id: Int) -> Double { defaults.double(forKey: "podcasts.pos.\(id)") }
    func setPosition(_ seconds: Double, of id: Int) { defaults.set(seconds, forKey: "podcasts.pos.\(id)") }
    func isFinished(_ id: Int) -> Bool { defaults.bool(forKey: "podcasts.done.\(id)") }
    func setFinished(_ done: Bool, _ id: Int) { defaults.set(done, forKey: "podcasts.done.\(id)") }

    /// "Played", "23 min left" or nil for an episode you haven't started.
    func progressText(_ episode: PodcastEpisode) -> String? {
        if isFinished(episode.id) { return "Played" }
        let at = position(of: episode.id)
        guard at > 5 else { return nil }
        if let d = episode.duration, d > at { return "\(Int(((d - at) / 60).rounded(.up))) min left" }
        return "Started"
    }
}

enum PodcastFormat {
    static func minutes(_ seconds: Double?) -> String? {
        guard let s = seconds, s > 0 else { return nil }
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60) hr \(m % 60) min" : "\(max(1, m)) min"
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func date(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: date)
    }

    static func episodeLine(_ e: PodcastEpisode) -> String {
        [date(e.releaseDate), minutes(e.duration)].compactMap { $0 }.joined(separator: " · ")
    }
}
