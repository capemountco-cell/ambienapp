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
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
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

    static let maxRecent = 8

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
}

/// User preferences, persisted in UserDefaults.
final class Settings: ObservableObject {
    static let thresholdChoices = [50, 60, 70, 80, 90]

    private let defaults: UserDefaults

    @Published var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "autoplay") } }
    @Published var threshold: Int { didSet { defaults.set(threshold, forKey: "threshold") } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoplay = defaults.object(forKey: "autoplay") as? Bool ?? true
        threshold = defaults.object(forKey: "threshold") as? Int ?? 60
        haptics = defaults.object(forKey: "haptics") as? Bool ?? true
    }

    /// Cycles 50 → 60 → … → 90 → 50.
    func cycleThreshold() {
        let choices = Self.thresholdChoices
        let i = choices.firstIndex(of: threshold) ?? 0
        threshold = choices[(i + 1) % choices.count]
    }
}
