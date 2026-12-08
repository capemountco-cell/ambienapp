import AppIntents
import SwiftUI
import WidgetKit

@main
struct MusieWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        FriendsWidget()
    }
}

// MARK: Data

struct FriendCard: Identifiable {
    let friend: FriendSnapshot
    let artwork: UIImage?
    var photo: UIImage? = nil
    var id: String { friend.id }
}

struct PodEntry: TimelineEntry {
    let date: Date
    let song: NowPlayingSnapshot?
    let artwork: UIImage?
    let friends: [FriendCard]
}

enum WidgetData {
    static func song() -> (NowPlayingSnapshot?, UIImage?) {
        guard let song = NowPlayingSnapshot.load() else { return (nil, nil) }
        let art = MusieShared.fileURL(NowPlayingSnapshot.artworkFile).flatMap { UIImage(contentsOfFile: $0.path) }
        return (song, art)
    }

    static func friends(limit: Int) async -> [FriendCard] {
        let list = await FriendsFeed.fetch() ?? FriendsStore.load()
        // Listening now first, then the most recent.
        let sorted = list.sorted { a, b in
            if a.live != b.live { return a.live }
            return (a.updatedAt ?? 0) > (b.updatedAt ?? 0)
        }
        var cards: [FriendCard] = []
        await AvatarCache.fetch(Array(sorted.prefix(limit)))
        for friend in sorted.prefix(limit) {
            cards.append(FriendCard(friend: friend, artwork: await ArtworkCache.image(for: friend.nowPlaying?.artworkUrl),
                                    photo: AvatarCache.image(for: friend)))
        }
        return cards
    }
}

extension NowPlayingSnapshot {
    static let sample = NowPlayingSnapshot(videoId: "", title: "Midnight City", artist: "M83", artworkURL: nil, isPlaying: true,
                                           elapsed: 34, duration: 243, savedAt: Date(), tint: [0.75, 0.6, 0.55, 0.9, 0.55, 0.3])
}

extension FriendSnapshot {
    static let sample = FriendSnapshot(id: "sample", name: "Maya",
                                       nowPlaying: FriendNowPlaying(videoId: "", title: "Retrograde", artist: "James Blake", artworkUrl: nil, playing: true, duration: 223),
                                       updatedAt: Date().timeIntervalSince1970, live: true)
}

// MARK: Look

enum PodStyle {
    static let bezel = LinearGradient(colors: [Color(red: 0.29, green: 0.29, blue: 0.314), Color(red: 0.15, green: 0.15, blue: 0.165)],
                                      startPoint: .top, endPoint: .bottom)
    static let glass = Color(red: 0.05, green: 0.05, blue: 0.06)
    static let label = Color.white.opacity(0.8)
    static let live = Color(red: 0.5, green: 0.82, blue: 0.55)
    static let liveOnLight = Color(red: 0.17, green: 0.54, blue: 0.24)

    /// The screen takes on the cover's colours, kept dark enough for white text.
    static func screen(_ song: NowPlayingSnapshot?) -> LinearGradient {
        guard let t = song?.tint, t.count == 6 else {
            return LinearGradient(colors: [Color(red: 0.25, green: 0.25, blue: 0.27), Color(red: 0.1, green: 0.1, blue: 0.11)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        let top = Color(hue: t[0], saturation: min(t[1], 0.8), brightness: min(t[2], 0.5))
        let bottom = Color(hue: t[3], saturation: min(t[4], 0.8), brightness: min(t[5], 0.22))
        return LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct CoverArt: View {
    let image: UIImage?
    let size: CGFloat
    var corner: CGFloat = 6

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.29, green: 0.29, blue: 0.31), Color(red: 0.15, green: 0.15, blue: 0.165)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
    }
}

struct Avatar: View {
    let friend: FriendSnapshot
    let size: CGFloat
    var ring: Color = .white
    var photo: UIImage? = nil

    var body: some View {
        FriendPhoto(friend: friend, photo: photo, size: size)
            .overlay(Circle().strokeBorder(ring, lineWidth: 2))
    }
}

// MARK: Mini Pod (what's playing)

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MusieShared.nowPlayingKind, provider: PodProvider()) { entry in
            PodWidgetView(entry: entry)
        }
        .configurationDisplayName("Mini Pod")
        .description("What's playing in Musie, with the wheel's controls.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

struct PodProvider: TimelineProvider {
    func placeholder(in context: Context) -> PodEntry {
        PodEntry(date: Date(), song: NowPlayingSnapshot.sample, artwork: nil, friends: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (PodEntry) -> Void) {
        let (song, art) = WidgetData.song()
        let friends = context.isPreview && context.family == .systemLarge ? [FriendCard(friend: .sample, artwork: nil)] : []
        completion(PodEntry(date: Date(), song: song ?? (context.isPreview ? NowPlayingSnapshot.sample : nil), artwork: art, friends: friends))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PodEntry>) -> Void) {
        let large = context.family == .systemLarge
        Task {
            let (song, art) = WidgetData.song()
            let friends = large ? await WidgetData.friends(limit: 3) : []
            let entry = PodEntry(date: Date(), song: song, artwork: art, friends: friends)
            // The app reloads this whenever the song changes; friends refresh on their own.
            let next = Date().addingTimeInterval(large ? 15 * 60 : 60 * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

struct PodWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PodEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            LockScreenSong(song: entry.song)
                .containerBackground(for: .widget) { Color.clear }
        case .systemSmall:
            SmallPod(entry: entry)
                .containerBackground(for: .widget) { PodStyle.bezel }
                .widgetURL(MusieLink.open.url)
        case .systemLarge:
            LargePod(entry: entry)
                .containerBackground(for: .widget) { PodStyle.bezel }
        default:
            MediumPod(entry: entry)
                .containerBackground(for: .widget) { PodStyle.bezel }
        }
    }
}

/// The pod's screen: cover, song and artist, and the song's progress.
struct PodScreen: View {
    let entry: PodEntry
    var coverSize: CGFloat
    var titleSize: CGFloat = 14
    var showProgress = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 9) {
                CoverArt(image: entry.artwork, size: coverSize)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.song?.title ?? "Nothing playing")
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(entry.song?.artist ?? "Open Musie to play")
                        .font(.system(size: titleSize - 2))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if showProgress, let song = entry.song {
                Spacer(minLength: 0)
                SongProgress(song: song)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PodStyle.screen(entry.song))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PodStyle.glass, lineWidth: 3))
    }
}

struct SongProgress: View {
    let song: NowPlayingSnapshot

    var body: some View {
        HStack(spacing: 6) {
            if song.isPlaying, song.duration > 0, song.endDate > Date() {
                Text(song.startDate, style: .timer)
                    .frame(width: 30, alignment: .leading)
                ProgressView(timerInterval: song.startDate...song.endDate, countsDown: false,
                             label: { EmptyView() }, currentValueLabel: { EmptyView() })
            } else {
                Text(Self.clock(song.elapsed))
                    .frame(width: 30, alignment: .leading)
                ProgressView(value: song.duration > 0 ? min(max(song.elapsed / song.duration, 0), 1) : 0)
            }
            Text(Self.clock(song.duration))
                .frame(width: 30, alignment: .trailing)
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.8))
        .tint(Color.white.opacity(0.9))
        .progressViewStyle(.linear)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

/// The click wheel, small: MUSIE on top, ⏮ ⏭ at the sides, play/pause at the bottom. The centre opens Musie.
struct MiniWheel: View {
    let song: NowPlayingSnapshot?
    let size: CGFloat
    /// Off on the small widget: only the centre button, which plays and pauses.
    var full = true

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.03)], center: UnitPoint(x: 0.5, y: 0.3),
                                         startRadius: 0, endRadius: size / 2))
            Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            if full {
                VStack(spacing: 0) {
                    Text("MUSIE")
                        .font(.system(size: max(8, size * 0.07), weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(PodStyle.label)
                        .padding(.top, size * 0.09)
                    Spacer(minLength: 0)
                    Button(intent: MusiePlayPauseIntent()) {
                        wheelIcon("playpause.fill")
                    }
                }
                HStack(spacing: 0) {
                    Button(intent: MusiePreviousIntent()) {
                        wheelIcon("backward.end.fill")
                    }
                    Spacer(minLength: 0)
                    Button(intent: MusieNextIntent()) {
                        wheelIcon("forward.end.fill")
                    }
                }
                Link(destination: MusieLink.open.url) {
                    centre
                }
                .accessibilityLabel("Open Musie")
            } else {
                Button(intent: MusiePlayPauseIntent()) {
                    ZStack {
                        centre
                        Image(systemName: song?.isPlaying == true ? "pause.fill" : "play.fill")
                            .font(.system(size: size * 0.16, weight: .bold))
                            .foregroundStyle(PodStyle.label)
                    }
                }
                .accessibilityLabel(song?.isPlaying == true ? "Pause" : "Play")
            }
        }
        .frame(width: size, height: size)
        .buttonStyle(.plain)
    }

    private var centre: some View {
        Circle()
            .fill(Color.black.opacity(0.18))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .frame(width: size * 0.38, height: size * 0.38)
    }

    private func wheelIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: max(10, size * 0.1), weight: .bold))
            .foregroundStyle(PodStyle.label)
            .frame(width: max(30, size * 0.3), height: max(30, size * 0.3))
            .contentShape(Rectangle())
    }
}

struct SmallPod: View {
    let entry: PodEntry

    var body: some View {
        GeometryReader { geo in
            let wheel = (geo.size.height - 20) * 0.42
            VStack(spacing: 6) {
                PodScreen(entry: entry, coverSize: 40, titleSize: 12, showProgress: false)
                MiniWheel(song: entry.song, size: wheel, full: false)
            }
            .padding(10)
        }
    }
}

struct MediumPod: View {
    let entry: PodEntry

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 12) {
                PodScreen(entry: entry, coverSize: 62)
                MiniWheel(song: entry.song, size: geo.size.height - 24)
            }
            .padding(12)
        }
    }
}

struct LargePod: View {
    let entry: PodEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PodScreen(entry: entry, coverSize: 96, titleSize: 16)
                .frame(height: 150)
            HStack(spacing: 4) {
                Text("FRIENDS")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.55))
                Spacer()
                Button(intent: MusiePreviousIntent()) { controlIcon("backward.end.fill") }
                Button(intent: MusiePlayPauseIntent()) { controlIcon(entry.song?.isPlaying == true ? "pause.fill" : "play.fill") }
                Button(intent: MusieNextIntent()) { controlIcon("forward.end.fill") }
            }
            .buttonStyle(.plain)
            if entry.friends.isEmpty {
                Link(destination: MusieLink.friends.url) {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add friends").font(.system(size: 13, weight: .semibold))
                            Text("Share your code in Musie › Friends").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
                        }
                    }
                    .foregroundStyle(.white)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entry.friends) { card in
                        FriendRow(card: card)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(PodStyle.label)
            .frame(width: 32, height: 26)
            .background(Capsule().fill(Color.white.opacity(0.1)))
            .contentShape(Rectangle())
    }
}

struct FriendRow: View {
    let card: FriendCard

    var body: some View {
        let row = HStack(spacing: 10) {
            Avatar(friend: card.friend, size: 30, ring: card.friend.live ? PodStyle.live : .clear, photo: card.photo)
            VStack(alignment: .leading, spacing: 2) {
                Text(songLine)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                FriendStatus(friend: card.friend, liveColor: PodStyle.live, idleColor: Color.white.opacity(0.55))
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if card.friend.nowPlaying != nil {
                CoverArt(image: card.artwork, size: 30, corner: 5)
            }
        }
        if let song = card.friend.nowPlaying {
            Link(destination: MusieLink.play(song).url) { row }
        } else {
            row
        }
    }

    private var songLine: String {
        guard let song = card.friend.nowPlaying else { return "Nothing played yet" }
        return song.artist.isEmpty ? song.title : "\(song.title) · \(song.artist)"
    }
}

/// "Maya · listening now", or "Jay · 12 min ago".
struct FriendStatus: View {
    let friend: FriendSnapshot
    let liveColor: Color
    let idleColor: Color

    var body: some View {
        if friend.live {
            Text("\(friend.displayName) · listening now").foregroundStyle(liveColor)
        } else if let date = friend.updatedDate, friend.nowPlaying != nil {
            (Text("\(friend.displayName) · ") + Text(date, style: .relative) + Text(" ago")).foregroundStyle(idleColor)
        } else {
            Text(friend.displayName).foregroundStyle(idleColor)
        }
    }
}

struct LockScreenSong: View {
    let song: NowPlayingSnapshot?

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .strokeBorder(.primary, lineWidth: 5)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(song?.title ?? "Musie")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                Text(song?.artist ?? "Nothing playing")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .widgetURL(MusieLink.open.url)
    }
}

// MARK: Friends

struct FriendsEntry: TimelineEntry {
    let date: Date
    let friends: [FriendCard]
}

struct FriendsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MusieShared.friendsKind, provider: FriendsProvider()) { entry in
            FriendsWidgetView(entry: entry)
        }
        .configurationDisplayName("Friends")
        .description("What your friends are playing, or just played. Tap to play it too.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
        .contentMarginsDisabled()
    }
}

struct FriendsProvider: TimelineProvider {
    func placeholder(in context: Context) -> FriendsEntry {
        FriendsEntry(date: Date(), friends: [FriendCard(friend: .sample, artwork: nil)])
    }

    func getSnapshot(in context: Context, completion: @escaping (FriendsEntry) -> Void) {
        let saved = FriendsStore.load().prefix(2).map { FriendCard(friend: $0, artwork: nil) }
        completion(FriendsEntry(date: Date(), friends: saved.isEmpty && context.isPreview ? [FriendCard(friend: .sample, artwork: nil)] : Array(saved)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FriendsEntry>) -> Void) {
        let limit = context.family == .systemMedium ? 2 : 1
        Task {
            let cards = await WidgetData.friends(limit: limit)
            // One entry a minute, so "19 min ago" moves on without showing seconds.
            let start = Date()
            let entries = (0..<15).map { FriendsEntry(date: start.addingTimeInterval(Double($0) * 60), friends: cards) }
            completion(Timeline(entries: entries, policy: .after(start.addingTimeInterval(15 * 60))))
        }
    }
}

struct FriendsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let entry: FriendsEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            FriendBadge(card: entry.friends.first)
                .containerBackground(for: .widget) { Color.clear }
        case .systemMedium:
            HStack(spacing: 0) {
                if entry.friends.isEmpty {
                    NoFriends(dark: scheme == .dark)
                } else {
                    ForEach(entry.friends) { card in
                        linked(card) { FriendTile(card: card, dark: scheme == .dark, now: entry.date) }
                        if card.id != entry.friends.last?.id {
                            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1).padding(.vertical, 14)
                        }
                    }
                }
            }
            .containerBackground(for: .widget) { background }
        default:
            Group {
                if let card = entry.friends.first {
                    FriendTile(card: card, dark: scheme == .dark, now: entry.date)
                        .widgetURL(card.friend.nowPlaying.map { MusieLink.play($0).url } ?? MusieLink.friends.url)
                } else {
                    NoFriends(dark: scheme == .dark).widgetURL(MusieLink.friends.url)
                }
            }
            .containerBackground(for: .widget) { background }
        }
    }

    private var background: Color {
        scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.12) : Color(red: 0.957, green: 0.957, blue: 0.965)
    }

    @ViewBuilder
    private func linked<Content: View>(_ card: FriendCard, @ViewBuilder content: () -> Content) -> some View {
        if let song = card.friend.nowPlaying {
            Link(destination: MusieLink.play(song).url) { content() }
        } else {
            content()
        }
    }
}

/// One friend: their face, the cover, a live dot and the song.
struct FriendTile: View {
    let card: FriendCard
    let dark: Bool
    /// The timeline entry's time, so "ago" is worked out per minute instead of ticking seconds.
    var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Avatar(friend: card.friend, size: 34, ring: dark ? Color(red: 0.11, green: 0.11, blue: 0.12) : .white, photo: card.photo)
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                Spacer(minLength: 0)
                CoverArt(image: card.artwork, size: 72, corner: 10)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if card.friend.live {
                    Circle().fill(liveColor).frame(width: 6, height: 6)
                }
                status
            }
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.7)
            .textCase(.uppercase)
            .lineLimit(1)
            HStack(alignment: .bottom, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(card.friend.nowPlaying?.title ?? "Nothing played yet")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(dark ? Color.white : Color(red: 0.07, green: 0.07, blue: 0.07))
                        .lineLimit(1)
                        .padding(.top, 3)
                    Text(card.friend.nowPlaying?.artist ?? " ")
                        .font(.system(size: 11))
                        .foregroundStyle(dark ? Color.white.opacity(0.65) : Color(red: 0.35, green: 0.35, blue: 0.38))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let song = card.friend.nowPlaying {
                    LikeHeart(song: song, dark: dark)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var liveColor: Color { dark ? PodStyle.live : PodStyle.liveOnLight }

    /// "19 min ago", "2 hr ago", "3 days ago", "just now": whole units, never seconds.
    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr ago" }
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    @ViewBuilder
    private var status: some View {
        let idle = dark ? Color.white.opacity(0.6) : Color(red: 0.42, green: 0.42, blue: 0.45)
        if card.friend.live {
            Text("\(card.friend.displayName) · now").foregroundStyle(liveColor)
        } else if let date = card.friend.updatedDate, card.friend.nowPlaying != nil {
            Text("\(card.friend.displayName) · \(Self.ago(date, now: now))").foregroundStyle(idle)
        } else {
            Text(card.friend.displayName).foregroundStyle(idle)
        }
    }
}

/// One tap adds your friend's song to your likes; filled once it's in them.
struct LikeHeart: View {
    let song: FriendNowPlaying
    let dark: Bool

    var body: some View {
        let liked = LikedSongs.contains(song.videoId)
        Button(intent: MusieLikeFriendSongIntent(song: song)) {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(liked ? Color.pink : (dark ? Color.white.opacity(0.8) : Color(red: 0.35, green: 0.35, blue: 0.38)))
                .frame(width: 28, height: 28)
                .background(Circle().fill(dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .disabled(liked)
        .accessibilityLabel(liked ? "\(song.title) is in your likes" : "Like \(song.title)")
    }
}

struct NoFriends: View {
    let dark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 22, weight: .semibold))
            Spacer(minLength: 0)
            Text("No friends yet")
                .font(.system(size: 14, weight: .bold))
            Text("Share your code in Musie › Friends")
                .font(.system(size: 11))
                .opacity(0.65)
        }
        .foregroundStyle(dark ? Color.white : Color(red: 0.07, green: 0.07, blue: 0.07))
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Lock Screen: a friend's photo (or initial), ringed while they're listening.
struct FriendBadge: View {
    let card: FriendCard?

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let card {
                if let photo = card.photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(Circle())
                        .padding(card.friend.live ? 4 : 0)
                        .widgetAccentable()
                } else {
                    Text(card.friend.initial)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                }
                if card.friend.live {
                    Circle().strokeBorder(.primary, lineWidth: 3)
                }
            } else {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 18, weight: .semibold))
            }
        }
        .widgetURL(card?.friend.nowPlaying.map { MusieLink.play($0).url } ?? MusieLink.friends.url)
    }
}
