import Foundation
import Security

/// Stores the anonymous device token in the Keychain so it survives reinstalls of the same build.
final class KeychainTokenStore: TokenStore, @unchecked Sendable {
    private let service: String
    private let account = "device-token"

    init(service: String = "app.musie.player") {
        self.service = service
    }

    func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let token = String(data: data, encoding: .utf8)
        // The widgets ask the server for friends with the same token.
        if let token, MusieShared.deviceToken != token { MusieShared.deviceToken = token }
        return token
    }

    func save(_ token: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        MusieShared.deviceToken = token
        guard let token, let data = token.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// What Musie keeps on the phone between launches: recent searches, the last queue (so Now Playing
/// comes back after a relaunch) and offline copies of likes and playlists.
struct LocalState: Codable, Equatable {
    var recentSearches: [String] = []
    var queue = PlayQueue()
    var likedIds: [String] = []
    var playlists: [PlaylistSummary] = []
    var lastResults: SearchResponse?
    /// Songs Shazam named, newest first. Optional so state saved by older builds still loads.
    var identifiedSongs: [IdentifiedSong]?

    static let maxRecent = 8
    static let maxIdentified = 20

    var identified: [IdentifiedSong] { identifiedSongs ?? [] }

    mutating func remember(identified song: IdentifiedSong) {
        var list = identified.filter { !($0.title == song.title && $0.artist == song.artist) }
        list.insert(song, at: 0)
        identifiedSongs = Array(list.prefix(Self.maxIdentified))
    }

    mutating func remember(search: String) {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > Self.maxRecent { recentSearches.removeLast(recentSearches.count - Self.maxRecent) }
    }
}

final class LocalStore {
    private let url: URL

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.url = dir.appendingPathComponent("musie-state.json")
        }
    }

    func load() -> LocalState {
        guard let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(LocalState.self, from: data) else {
            return LocalState()
        }
        return state
    }

    func save(_ state: LocalState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Where the saved "Inspired by" playlists live, next to the state file.
    var inspiredCacheURL: URL {
        url.deletingPathExtension().appendingPathExtension("inspired.json")
    }
}

/// "Inspired by" playlists kept on the device, so a song that comes round again shows the same
/// list straight away, without asking the server (or the AI) again. Keeps the most recently used.
final class InspiredCache {
    private struct Entry: Codable {
        var list: InspiredPlaylist
        var used: Date
    }

    static let limit = 300
    private let url: URL
    private lazy var entries: [String: Entry] = {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return saved
    }()

    init(url: URL) { self.url = url }

    func list(for key: String) -> InspiredPlaylist? {
        guard var entry = entries[key] else { return nil }
        entry.used = Date()
        entries[key] = entry
        return entry.list
    }

    func save(_ list: InspiredPlaylist, for key: String) {
        entries[key] = Entry(list: list, used: Date())
        if entries.count > Self.limit {
            let oldest = entries.sorted { $0.value.used < $1.value.used }.prefix(entries.count - Self.limit)
            for (k, _) in oldest { entries.removeValue(forKey: k) }
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// The player body's backdrop. Classic is the original porcelain; the rest are bright neon gradients.
enum BodyTheme: String, CaseIterable, Codable {
    case classic, lime, electric, hotPink, tangerine, ultraviolet, sunshine

    var name: String {
        switch self {
        case .classic: return "Classic"
        case .lime: return "Lime"
        case .electric: return "Electric Blue"
        case .hotPink: return "Hot Pink"
        case .tangerine: return "Tangerine"
        case .ultraviolet: return "Ultraviolet"
        case .sunshine: return "Sunshine"
        }
    }

    var next: BodyTheme {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// User preferences, persisted in UserDefaults.
final class Settings: ObservableObject {
    static let thresholdChoices = [50, 60, 70, 80, 90]

    private let defaults: UserDefaults

    @Published var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "autoplay") } }
    @Published var threshold: Int { didSet { defaults.set(threshold, forKey: "threshold") } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
    @Published var theme: BodyTheme { didSet { defaults.set(theme.rawValue, forKey: "theme") } }
    /// Off by default: Now Playing shows the album cover and the video plays out of sight.
    @Published var showVideo: Bool { didSet { defaults.set(showVideo, forKey: "showVideo") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoplay = defaults.object(forKey: "autoplay") as? Bool ?? true
        threshold = defaults.object(forKey: "threshold") as? Int ?? 60
        haptics = defaults.object(forKey: "haptics") as? Bool ?? true
        theme = (defaults.string(forKey: "theme")).flatMap(BodyTheme.init(rawValue:)) ?? .classic
        showVideo = defaults.object(forKey: "showVideo") as? Bool ?? false
    }

    /// Cycles 50 → 60 → … → 90 → 50.
    func cycleThreshold() {
        let choices = Self.thresholdChoices
        let i = choices.firstIndex(of: threshold) ?? 0
        threshold = choices[(i + 1) % choices.count]
    }

    /// Cycles Classic → Lime → … → Sunshine → Classic.
    func cycleTheme() {
        theme = theme.next
    }
}
