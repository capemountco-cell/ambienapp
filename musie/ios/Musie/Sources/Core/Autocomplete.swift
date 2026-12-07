import Foundation

/// Spelling help while typing in Search: what people search for on YouTube that starts like what
/// was typed ("bilie eil" → "Billie Eilish"). A protocol so tests can fake it.
protocol Suggesting: Sendable {
    func suggestions(for text: String) async throws -> [String]
}

enum Autocomplete {
    /// Most suggestions worth showing under the search field.
    static let limit = 4

    /// Suggestions that aren't songs or artists (talk, karaoke, live shows…).
    private static let blocked: Set<String> = [
        "karaoke", "interview", "reaction", "react", "snl", "halftime", "concert", "tour", "live", "lyrics",
        "tutorial", "cover", "covers", "news", "podcast", "funny", "meme", "edit", "shorts", "tiktok", "1", "hour",
        "slowed", "reverb", "sped", "8d", "nightcore", "instrumental", "behind", "scenes", "vs", "fortnite",
    ]

    /// Cleans the raw list: song-and-artist suggestions only, no repeats, none the same as what was
    /// typed, at most `limit`, each word capitalised ("billie eilish" → "Billie Eilish").
    static func clean(_ raw: [String], typed: String) -> [String] {
        let typedKey = key(typed)
        var seen = Set<String>()
        var out: [String] = []
        for s in raw {
            let k = key(s)
            guard !k.isEmpty, k != typedKey, !seen.contains(k) else { continue }
            if k.split(separator: " ").contains(where: { blocked.contains(String($0)) }) { continue }
            seen.insert(k)
            out.append(display(s))
            if out.count >= limit { break }
        }
        return out
    }

    static func key(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Capitalises each word's first letter, leaving the rest as it is.
    static func display(_ text: String) -> String {
        key(text).split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The suggest service's answer: `["query", ["suggestion", …], …]`.
    static func parse(_ data: Data) -> [String] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count > 1,
              let list = array[1] as? [Any] else { return [] }
        return list.compactMap { $0 as? String }
    }
}

/// YouTube's own search suggestions, asked straight from the phone: free, no key, and it fixes
/// misspellings. Nothing goes through Musie's server.
struct YouTubeSuggest: Suggesting {
    var session: URLSession = .shared

    func suggestions(for text: String) async throws -> [String] {
        var url = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
        url.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "ds", value: "yt"),
            URLQueryItem(name: "hl", value: Locale.current.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "q", value: text),
        ]
        var request = URLRequest(url: url.url!, timeoutInterval: 4)
        request.cachePolicy = .returnCacheDataElseLoad
        let (data, _) = try await session.data(for: request)
        return Autocomplete.clean(Autocomplete.parse(data), typed: text)
    }
}
