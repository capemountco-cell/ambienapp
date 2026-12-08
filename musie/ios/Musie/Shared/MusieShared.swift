import AppIntents
import Foundation
import SwiftUI
import UIKit
import WidgetKit

// Compiled into both the Musie app and its Home Screen widgets. They share an App Group: the app
// writes what's playing there, and the widgets read it.

enum MusieShared {
    /// The App Group the app and widgets share. Sideloading tools re-sign the app with their own
    /// team and often rename the group (AltStore adds the team id, for one), so the name is read
    /// from the provisioning profile installed with this bundle; the built-in name is the fallback.
    static let appGroup: String = installedAppGroup() ?? defaultAppGroup
    static let defaultAppGroup = "group.app.musie.player"
    static let nowPlayingKind = "MusieNowPlaying"
    static let friendsKind = "MusieFriends"
    static let defaultBaseURL = URL(string: "https://qxicmbqqyedtggaowvrr.supabase.co/functions/v1/musie-api")!

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

    /// The app's anonymous device token, so the Friends widget can ask the server on its own.
    static var deviceToken: String? {
        get { defaults?.string(forKey: "deviceToken") }
        set { defaults?.set(newValue, forKey: "deviceToken") }
    }

    static var baseURL: URL {
        get { defaults?.string(forKey: "apiBase").flatMap(URL.init(string:)) ?? defaultBaseURL }
        set { defaults?.set(newValue.absoluteString, forKey: "apiBase") }
    }

    /// Friends live in their own small server function next to musie-api.
    static func friendsURL(for base: URL) -> URL {
        base.deletingLastPathComponent().appendingPathComponent("musie-friends")
    }

    static func fileURL(_ name: String) -> URL? {
        container?.appendingPathComponent(name)
    }

    /// The App Group named in this bundle's embedded.mobileprovision (the app's, or the widget
    /// extension's own), preferring one with "musie" in it. Nil when there is no profile.
    static func installedAppGroup(bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return appGroup(inProvisioningProfile: data)
    }

    /// A provisioning profile is a signed envelope around a plain XML plist; the groups sit under
    /// Entitlements › com.apple.security.application-groups.
    static func appGroup(inProvisioningProfile data: Data) -> String? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else { return nil }
        let real = groups.filter { !$0.contains("*") }
        return real.first { $0.lowercased().contains("musie") } ?? real.first
    }
}

// MARK: What's playing

/// The song on the Mini Pod widget, saved by the app whenever the song or play/pause changes.
struct NowPlayingSnapshot: Codable, Equatable {
    var videoId: String
    var title: String
    var artist: String
    var artworkURL: String?
    var isPlaying: Bool
    /// Seconds into the song when this was saved.
    var elapsed: Double
    var duration: Double
    var savedAt: Date
    /// The cover's two main colours as hue, saturation, brightness (six numbers), or nil.
    var tint: [Double]?

    static let key = "nowPlaying"
    static let artworkFile = "nowplaying-art.jpg"

    static func load() -> NowPlayingSnapshot? {
        guard let data = MusieShared.defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        MusieShared.defaults?.set(data, forKey: Self.key)
    }

    static func remove() {
        MusieShared.defaults?.removeObject(forKey: key)
        if let file = MusieShared.fileURL(artworkFile) { try? FileManager.default.removeItem(at: file) }
    }

    /// When the song started, counting back from when this was saved.
    var startDate: Date { savedAt.addingTimeInterval(-elapsed) }
    var endDate: Date { startDate.addingTimeInterval(duration) }

    /// The same on the widget: a new save is only needed when one of these changes.
    func looksSame(as other: NowPlayingSnapshot) -> Bool {
        videoId == other.videoId && title == other.title && artist == other.artist && artworkURL == other.artworkURL
            && isPlaying == other.isPlaying && tint == other.tint && abs(duration - other.duration) < 1
            && abs(startDate.timeIntervalSince(other.startDate)) < 3
    }
}

// MARK: Friends

struct FriendNowPlaying: Codable, Equatable, Hashable {
    let videoId: String
    let title: String
    let artist: String
    let artworkUrl: String?
    let playing: Bool
    let duration: Double?
}

/// A friend and the last song they played in Musie.
struct FriendSnapshot: Codable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String?
    let nowPlaying: FriendNowPlaying?
    /// Seconds since 1970 when their song last changed, or nil.
    let updatedAt: Double?
    /// Playing right now (the server checks it's recent).
    let live: Bool
    /// Seconds since 1970 when their profile photo last changed, or nil for no photo.
    var avatarAt: Double? = nil

    var displayName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Friend" : trimmed
    }

    var initial: String { String(displayName.prefix(1)).uppercased() }
    var updatedDate: Date? { updatedAt.map { Date(timeIntervalSince1970: $0) } }

    /// Two colours for the avatar, picked from the id so a friend keeps theirs.
    var avatarColors: [Color] {
        let pairs: [[Color]] = [
            [Color(red: 0.95, green: 0.65, blue: 0.35), Color(red: 0.75, green: 0.22, blue: 0.17)],
            [Color(red: 0.56, green: 0.49, blue: 0.76), Color(red: 0.23, green: 0.18, blue: 0.42)],
            [Color(red: 0.18, green: 0.36, blue: 0.23), Color(red: 0.65, green: 0.79, blue: 0.54)],
            [Color(red: 0.06, green: 0.23, blue: 0.34), Color(red: 0.35, green: 0.64, blue: 0.78)],
            [Color(red: 0.84, green: 0.50, blue: 0.63), Color(red: 0.45, green: 0.20, blue: 0.32)],
        ]
        let sum = id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return pairs[abs(sum) % pairs.count]
    }
}

enum FriendsStore {
    static let key = "friends"

    static func load() -> [FriendSnapshot] {
        guard let data = MusieShared.defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([FriendSnapshot].self, from: data)) ?? []
    }

    static func save(_ friends: [FriendSnapshot]) {
        guard let data = try? JSONEncoder().encode(friends) else { return }
        MusieShared.defaults?.set(data, forKey: key)
    }
}

/// Asks the server for friends' songs. Used by the widgets, which can't reach the app's code.
enum FriendsFeed {
    static func fetch() async -> [FriendSnapshot]? {
        guard let token = MusieShared.deviceToken else { return nil }
        var request = URLRequest(url: MusieShared.friendsURL(for: MusieShared.baseURL).appendingPathComponent("friends"))
        request.setValue(token, forHTTPHeaderField: "X-Musie-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        guard let result = try? await URLSession.shared.data(for: request),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        struct Wrapper: Decodable { let friends: [FriendSnapshot] }
        guard let friends = try? JSONDecoder().decode(Wrapper.self, from: result.0).friends else { return nil }
        FriendsStore.save(friends)
        return friends
    }
}

// MARK: Profile photos

/// Friends' profile photos (and your own) as small JPEGs in the App Group, so the app and the
/// widgets draw them without the network. A friend's file is named after when their photo changed.
enum AvatarCache {
    static let mineFile = "avatar-me.jpg"
    /// The side of the square photo the app uploads, in pixels.
    static let side: CGFloat = 256
    private static let memory = NSCache<NSString, UIImage>()

    static func fileName(for friend: FriendSnapshot) -> String? {
        friend.avatarAt.map { "avatar-\(friend.id)-\(Int($0)).jpg" }
    }

    /// The friend's photo if it's already on the phone.
    static func image(for friend: FriendSnapshot) -> UIImage? {
        guard let name = fileName(for: friend) else { return nil }
        if let hit = memory.object(forKey: name as NSString) { return hit }
        guard let file = MusieShared.fileURL(name), let image = UIImage(contentsOfFile: file.path) else { return nil }
        memory.setObject(image, forKey: name as NSString)
        return image
    }

    /// Downloads photos that are new or changed. True when any arrived.
    @discardableResult
    static func fetch(_ friends: [FriendSnapshot]) async -> Bool {
        guard let token = MusieShared.deviceToken else { return false }
        var got = false
        for friend in friends {
            guard let name = fileName(for: friend), let file = MusieShared.fileURL(name),
                  !FileManager.default.fileExists(atPath: file.path) else { continue }
            var request = URLRequest(url: MusieShared.friendsURL(for: MusieShared.baseURL)
                .appendingPathComponent("friends").appendingPathComponent(friend.id).appendingPathComponent("avatar"))
            request.setValue(token, forHTTPHeaderField: "X-Musie-Token")
            request.timeoutInterval = 15
            guard let result = try? await URLSession.shared.data(for: request),
                  let http = result.1 as? HTTPURLResponse, http.statusCode == 200, UIImage(data: result.0) != nil else { continue }
            removeOld(friendId: friend.id)
            try? result.0.write(to: file)
            got = true
        }
        return got
    }

    private static func removeOld(friendId: String) {
        guard let dir = MusieShared.container,
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in files where name.hasPrefix("avatar-\(friendId)-") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Your own photo, as you chose it.
    static var mine: UIImage? {
        MusieShared.fileURL(mineFile).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    static func saveMine(_ jpeg: Data?) {
        guard let file = MusieShared.fileURL(mineFile) else { return }
        if let jpeg { try? jpeg.write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// Any picture → the centre square, `side` pixels across, as a JPEG small enough to upload.
    static func squareJPEG(_ image: UIImage) -> Data? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let crop = min(pixels.width, pixels.height)
        let scale = side / crop
        let drawn = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        for quality in [0.8, 0.6, 0.4] as [CGFloat] {
            if let data = square.jpegData(compressionQuality: quality), data.count < 55_000 { return data }
        }
        return nil
    }
}

/// A friend's round photo, or their initial on their two colours when they haven't chosen one.
struct FriendPhoto: View {
    let friend: FriendSnapshot
    let photo: UIImage?
    let size: CGFloat

    var body: some View {
        if let photo {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            Text(friend.initial)
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(LinearGradient(colors: friend.avatarColors, startPoint: .topLeading, endPoint: .bottomTrailing)))
        }
    }
}

// MARK: Friend codes and links

/// Six letters and digits, shown as K7Q-4F2. No 0/O or 1/I, so it reads back without mistakes.
enum FriendCode {
    static func normalize(_ text: String) -> String {
        String(text.uppercased().unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }.map(Character.init))
    }

    static func display(_ code: String) -> String {
        let n = normalize(code)
        guard n.count == 6 else { return n }
        return "\(n.prefix(3))-\(n.suffix(3))"
    }

    static func isComplete(_ text: String) -> Bool {
        normalize(text).count == 6
    }
}

/// musie:// links: the widgets open the app with these, and a friend's QR code holds one.
enum MusieLink: Equatable {
    case open
    case friends
    case add(code: String)
    case play(videoId: String, title: String, artist: String, artwork: String?)

    var url: URL {
        var c = URLComponents()
        c.scheme = "musie"
        switch self {
        case .open:
            c.host = "open"
        case .friends:
            c.host = "friends"
        case let .add(code):
            c.host = "add"
            c.path = "/" + FriendCode.normalize(code)
        case let .play(videoId, title, artist, artwork):
            c.host = "play"
            var items = [URLQueryItem(name: "v", value: videoId), URLQueryItem(name: "t", value: title), URLQueryItem(name: "a", value: artist)]
            if let artwork { items.append(URLQueryItem(name: "art", value: artwork)) }
            c.queryItems = items
        }
        return c.url ?? URL(string: "musie://open")!
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "musie" else { return nil }
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let value = { (name: String) in c?.queryItems?.first { $0.name == name }?.value }
        switch url.host?.lowercased() {
        case "open": self = .open
        case "friends": self = .friends
        case "add":
            let code = FriendCode.normalize(url.path)
            guard code.count == 6 else { return nil }
            self = .add(code: code)
        case "play":
            guard let v = value("v"), !v.isEmpty else { return nil }
            self = .play(videoId: v, title: value("t") ?? "", artist: value("a") ?? "", artwork: value("art"))
        default:
            return nil
        }
    }

    static func play(_ song: FriendNowPlaying) -> MusieLink {
        .play(videoId: song.videoId, title: song.title, artist: song.artist, artwork: song.artworkUrl)
    }
}

// MARK: Artwork

/// Small copies of covers in the App Group, so widgets draw them without the network.
enum ArtworkCache {
    static func download(_ url: URL, maxPixels: CGFloat = 300) async -> Data? {
        guard let result = try? await URLSession.shared.data(from: url), let image = UIImage(data: result.0) else { return nil }
        return downscale(image, maxPixels: maxPixels).jpegData(compressionQuality: 0.85)
    }

    static func image(for urlString: String?) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        let file = MusieShared.fileURL("art-\(stableHash(urlString)).jpg")
        if let file, let image = UIImage(contentsOfFile: file.path) { return image }
        guard let data = await download(url, maxPixels: 200) else { return nil }
        if let file { try? data.write(to: file) }
        return UIImage(data: data)
    }

    static func downscale(_ image: UIImage, maxPixels: CGFloat) -> UIImage {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        guard longest > maxPixels, longest > 0 else { return image }
        let ratio = maxPixels / longest
        let size = CGSize(width: (image.size.width * image.scale * ratio).rounded(), height: (image.size.height * image.scale * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// FNV-1a: the same in every process, unlike `hashValue`.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

// MARK: Widget buttons

enum WidgetCommand: String {
    case playPause, next, previous
}

/// The app sets `handler` at launch. The widget's buttons are audio intents, which iOS runs inside
/// the app (starting it in the background if needed), so they reach the player directly.
@MainActor
enum WidgetCommands {
    static var handler: ((WidgetCommand) -> Void)?

    static func run(_ command: WidgetCommand) {
        handler?(command)
    }
}

struct MusiePlayPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description: IntentDescription = IntentDescription("Plays or pauses the song in Musie.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        WidgetCommands.run(.playPause)
        return .result()
    }
}

struct MusieNextIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"
    static var description: IntentDescription = IntentDescription("Skips to the next song in Musie.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        WidgetCommands.run(.next)
        return .result()
    }
}

struct MusiePreviousIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Song"
    static var description: IntentDescription = IntentDescription("Goes back to the previous song in Musie.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        WidgetCommands.run(.previous)
        return .result()
    }
}

// MARK: Liking a friend's song from the widget

/// The ids of your liked songs, shared with the widgets so a heart shows filled. The app writes it
/// whenever its likes change; the widget's heart adds to it.
enum LikedSongs {
    static let key = "likedVideoIds"

    static func load() -> Set<String> {
        Set(MusieShared.defaults?.stringArray(forKey: key) ?? [])
    }

    static func save(_ ids: [String]) {
        MusieShared.defaults?.set(Array(ids.prefix(1000)), forKey: key)
    }

    static func contains(_ videoId: String) -> Bool { load().contains(videoId) }

    static func add(_ videoId: String) {
        var ids = MusieShared.defaults?.stringArray(forKey: key) ?? []
        guard !ids.contains(videoId) else { return }
        ids.insert(videoId, at: 0)
        save(ids)
    }

    /// Asks the server to like the song. Every song a friend can play came from the server, so it knows it.
    static func like(videoId: String) async throws {
        guard let token = MusieShared.deviceToken else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: MusieShared.baseURL.appendingPathComponent("likes"))
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-Musie-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: ["videoId": videoId, "liked": true])
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}

/// The heart on the Friends widget: likes the song your friend is playing, in one tap.
struct MusieLikeFriendSongIntent: AppIntent {
    static var title: LocalizedStringResource = "Like Friend's Song"
    static var description: IntentDescription = IntentDescription("Adds the song your friend is playing to your likes in Musie.")
    static var isDiscoverable = false

    @Parameter(title: "Video") var videoId: String
    @Parameter(title: "Title") var songTitle: String
    @Parameter(title: "Artist") var artist: String
    @Parameter(title: "Cover") var artworkURL: String?

    init() {}

    init(song: FriendNowPlaying) {
        videoId = song.videoId
        songTitle = song.title
        artist = song.artist
        artworkURL = song.artworkUrl
    }

    func perform() async throws -> some IntentResult {
        // Filled at once; the server catches up. If it fails, the heart empties on the next refresh.
        LikedSongs.add(videoId)
        try await LikedSongs.like(videoId: videoId)
        WidgetCenter.shared.reloadTimelines(ofKind: MusieShared.friendsKind)
        return .result()
    }
}
