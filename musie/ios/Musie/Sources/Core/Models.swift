import Foundation

struct Track: Codable, Hashable, Identifiable {
    let videoId: String
    let title: String
    let channel: String
    let thumbnailUrl: String?
    let durationSeconds: Int?

    var id: String { videoId }
}

/// The AI's verdict on one pick: a 0–100 relevance score and the reasons behind it.
struct Scorecard: Codable, Hashable, Identifiable {
    let id: String
    let videoId: String
    let query: String
    let score: Int
    let reasons: [String]
    let tags: [String]
    let createdAt: String
}

struct Pick: Codable, Hashable, Identifiable {
    let track: Track
    let scorecard: Scorecard?

    var id: String { track.videoId }
    var score: Int? { scorecard?.score }
}

struct SearchResponse: Codable, Hashable {
    let query: String
    let interpretation: String
    let playlistName: String
    let moodTags: [String]
    let picks: [Pick]
}

struct PlaylistSummary: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let mood: String
    let description: String
    let isGenerated: Bool
    let trackCount: Int
    let updatedAt: String
}

struct PlaylistDetail: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let mood: String
    let description: String
    let isGenerated: Bool
    let trackCount: Int
    let updatedAt: String
    let items: [Pick]

    var summary: PlaylistSummary {
        PlaylistSummary(id: id, name: name, mood: mood, description: description, isGenerated: isGenerated, trackCount: trackCount, updatedAt: updatedAt)
    }
}

/// One song in an "Inspired by" playlist: named by the AI, checked against Apple's catalog (cover
/// included). It has no YouTube video until it's played.
struct InspiredSong: Codable, Hashable, Identifiable {
    let title: String
    let artist: String
    let year: Int?
    let album: String?
    let artworkUrl: String?
    /// Set for a song picked from the listener's likes (Mood): the very video they liked, so it
    /// plays without looking it up.
    var videoId: String? = nil
    var durationSeconds: Int? = nil

    var id: String { "\(title)|\(artist)".lowercased() }
}

/// A playlist the AI curated from the song that's playing: the brief it wrote, then the songs.
struct InspiredPlaylist: Codable, Hashable {
    struct Seed: Codable, Hashable {
        let title: String
        let artist: String
    }

    let seed: Seed
    let name: String
    let brief: String
    let songs: [InspiredSong]
}

/// The YouTube videos found for some inspired songs, and the songs YouTube had no official video for.
/// A mood's playlist, curated by the AI for this listener (musie-api's /moods/playlist). `tunedBy`
/// is how many of their plays, likes and skips in this mood shaped it.
struct MoodPlaylist: Codable, Hashable {
    let name: String
    let brief: String
    let songs: [InspiredSong]
    var tunedBy: Int? = nil
}

/// What a play in a mood said about the song, for the next mood playlist.
enum MoodSignal: String, Codable {
    case played, skipped, liked
}

struct InspiredPlay: Codable, Hashable {
    struct Song: Codable, Hashable {
        let title: String
        let artist: String
    }

    let picks: [Pick]
    let missing: [Song]
}

struct HistoryItem: Codable, Hashable {
    let playedAt: String
    let track: Track
    let scorecard: Scorecard?

    var pick: Pick { Pick(track: track, scorecard: scorecard) }
}

struct LikeItem: Codable, Hashable {
    let likedAt: String
    let track: Track
}

struct ServerHealth: Codable, Hashable {
    let ok: Bool
    let database: Bool
    let openai: Bool
    let youtube: Bool

    var summary: String {
        if !ok || !database { return "Server offline" }
        if !openai && !youtube { return "Needs OpenAI + YouTube keys" }
        if !openai { return "Needs OpenAI key" }
        if !youtube { return "Needs YouTube key" }
        return "All systems go"
    }
}

enum Format {
    /// 3:07, 1:02:03
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// A short word for a relevance score, used next to the number on scorecards.
    static func verdict(_ score: Int) -> String {
        switch score {
        case 90...: return "Perfect fit"
        case 75..<90: return "Strong match"
        case 60..<75: return "Good match"
        case 40..<60: return "Loose match"
        default: return "Off-mood"
        }
    }
}
