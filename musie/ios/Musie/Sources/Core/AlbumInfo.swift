import Foundation

/// What Apple's catalog says about the song a YouTube video plays: clean title, artist, album and cover.
struct AlbumInfo: Codable, Hashable {
    let title: String
    let artist: String
    let album: String
    let artworkURL: URL?
}

/// Matches YouTube videos to songs in Apple's iTunes catalog (no key needed).
enum AlbumMatch {
    private static let noise = ["official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "hd", "4k", "mv", "music"]

    /// "FUERZA REGIDA - QUE NO QUEDE HUELLA (LIVE SESSION)" on "FUERZA REGIDA" → ("QUE NO QUEDE HUELLA", "FUERZA REGIDA").
    /// "Billie Eilish - Topic" → "Billie Eilish", "TaylorSwiftVEVO" → "TaylorSwift".
    static func cleanArtist(_ channel: String) -> String {
        var artist = channel
        for suffix in [" - Topic", "VEVO", " Official", " Music"] where artist.hasSuffix(suffix) {
            artist = String(artist.dropLast(suffix.count))
        }
        return artist.trimmingCharacters(in: .whitespaces)
    }

    static func guess(title: String, channel: String) -> (song: String, artist: String) {
        var artist = cleanArtist(channel)
        var song = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        for dash in [" - ", " – ", " — ", " | "] {
            if let range = song.range(of: dash) {
                let left = String(song[..<range.lowerBound]), right = String(song[range.upperBound...])
                artist = left
                song = right
                break
            }
        }
        song = song.replacingOccurrences(of: #"\s+(ft\.?|feat\.?|featuring)\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let words = song.split(separator: " ").filter { !noise.contains($0.lowercased()) }
        return (words.joined(separator: " ").trimmingCharacters(in: .whitespaces), artist.trimmingCharacters(in: .whitespaces))
    }

    static func words(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let cleaned = folded.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        return Set(cleaned.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    /// True when the search is just an artist's name ("justin bieber"), not a song: every word of it
    /// is in the artist of the top result and of most of the top five, and it names no song title.
    /// "hold on justin bieber" or "hold on" are song searches.
    static func isArtistSearch(_ query: String, picks: [Pick]) -> Bool {
        let q = words(query)
        let top = Array(picks.prefix(5))
        guard !q.isEmpty, let first = top.first else { return false }
        // Letters only, so "justin bieber" also matches a "JustinBieberVEVO" channel.
        func squash(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let squashed = squash(query)
        func isArtistHit(_ pick: Pick) -> Bool {
            let guess = guess(title: pick.track.title, channel: pick.track.channel)
            let artistNames = [guess.artist, cleanArtist(pick.track.channel)]
            let title = words(guess.song)
            if !title.isEmpty, q.isSubset(of: title) { return false }
            return artistNames.contains { q.isSubset(of: words($0)) || (squashed.count >= 3 && squash($0).contains(squashed)) }
        }
        guard isArtistHit(first) else { return false }
        return top.filter(isArtistHit).count * 2 >= top.count
    }

    /// Share of `wanted`'s words found in `candidate`.
    static func overlap(_ wanted: String, _ candidate: String) -> Double {
        let w = words(wanted)
        guard !w.isEmpty else { return 0 }
        return Double(w.intersection(words(candidate)).count) / Double(w.count)
    }

    struct Result: Decodable {
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let artworkUrl100: String?
    }

    /// The best catalog song for this video, or nil when nothing is a convincing match.
    static func best(_ results: [Result], song: String, artist: String) -> AlbumInfo? {
        let scored = results.compactMap { r -> (Double, Result)? in
            guard let name = r.trackName, let by = r.artistName else { return nil }
            let titleFit = max(overlap(song, name), overlap(name, song))
            let artistFit = max(overlap(artist, by), overlap(by, artist))
            guard titleFit >= 0.6, artistFit >= 0.5 else { return nil }
            return (titleFit * 2 + artistFit, r)
        }
        guard let top = scored.max(by: { $0.0 < $1.0 })?.1 else { return nil }
        let art = top.artworkUrl100.map { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }.flatMap(URL.init(string:))
        return AlbumInfo(title: top.trackName ?? song, artist: top.artistName ?? artist, album: top.collectionName ?? "", artworkURL: art)
    }
}

/// Looks songs up on itunes.apple.com and remembers the answers for this session.
actor AlbumLookup {
    /// Shared by screens that only want covers (Cover Flow), so a song is looked up once.
    static let shared = AlbumLookup()
    private var cache: [String: AlbumInfo?] = [:]
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func info(for track: Track) async -> AlbumInfo? {
        if let known = cache[track.videoId] { return known }
        let (song, artist) = AlbumMatch.guess(title: track.title, channel: track.channel)
        var found: AlbumInfo?
        if !song.isEmpty {
            var url = URLComponents(string: "https://itunes.apple.com/search")!
            url.queryItems = [
                URLQueryItem(name: "term", value: "\(artist) \(song)"),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
            ]
            struct Response: Decodable { let results: [AlbumMatch.Result] }
            if let u = url.url, let reply = try? await session.data(from: u),
               let response = try? JSONDecoder().decode(Response.self, from: reply.0) {
                found = AlbumMatch.best(response.results, song: song, artist: artist)
            }
        }
        cache[track.videoId] = found
        return found
    }
}
