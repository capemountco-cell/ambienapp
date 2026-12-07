import SwiftUI
import WebKit
import UIKit

/// The glass screen: title bar, the docked YouTube player whenever something is loaded, and the
/// current menu.
struct DeviceScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: PlayerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Screens that paint themselves dark right to the edge.
    private var darkScreen: Bool {
        switch model.screen {
        case .nowPlaying, .podcastEpisode, .moods, .playlists: return true
        case .liked: return !model.likedList.isEmpty
        default: return false
        }
    }

    /// Changes whenever another screen comes up.
    private var screenKey: String { "\(model.stack.count)|\(model.screen.title)" }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let pick = player.current, model.screen != .nowPlaying, !model.podcastInCharge {
                    // In the menus the song keeps playing; the title bar carries it so the list gets the screen.
                    NowPlayingBar(pick: pick, player: player, showVideo: model.settings.showVideo) { model.showNowPlaying() }
                        .transition(.opacity)
                } else {
                    TitleBar(title: model.screen.title, isHome: model.screen == .main, state: player.state, hasTrack: player.current != nil)
                        .transition(.opacity)
                }
            }
            // The live video can only sit in one place at a time, so with video on the bar swaps at once.
            .animation(model.settings.showVideo ? nil : Theme.screenFade, value: model.screen == .nowPlaying)
            if player.current != nil, model.screen == .nowPlaying, model.settings.showVideo {
                PlayerDock(player: player)
            }
            // Loading never covers the screen: a slim strip under the title bar while the song and
            // menus stay visible and usable.
            if let busy = model.busy, !model.loadingShownInList {
                BusyStrip(message: busy)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            ZStack {
                // Every screen change cross-fades, like the colours do: Cover Flow into Now Playing,
                // a menu into the next one, and back again.
                content
                    .id(screenKey)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : Theme.screenFade, value: screenKey)
            .overlay(alignment: .bottom) { ToastView(model: model, player: player) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.busy)
        .background(alignment: .topLeading) {
            // With video off the player still has to live in the window to keep playing: keep it tiny and out of sight.
            if player.current != nil, !model.settings.showVideo {
                YouTubePlayerView(webView: player.webView)
                    .frame(width: 2, height: 2)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // The base fills the whole screen, edge to edge, so nothing above it (the title bar, the
        // loading strip) sticks out past it. Under dark screens it's dark too, so the curve's soft
        // edge pixels never show a light hairline.
        .background(darkScreen ? Color.black : Theme.screen)
        .compositingGroup()
        .clipShape(RoundedRectangle(cornerRadius: Theme.screenCorner, style: .continuous))
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: Theme.bezelCorner, style: .continuous)
                .fill(Theme.bezel)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
        )
    }

    @ViewBuilder
    private var content: some View {
        switch model.screen {
        case .nowPlaying:
            NowPlayingDetail(model: model, player: player)
        case let .scorecard(pick):
            VStack(spacing: 0) {
                ScorecardHeader(pick: pick)
                MenuList(model: model)
            }
        case .identify:
            VStack(spacing: 0) {
                IdentifyHeader(state: model.identifyState)
                MenuList(model: model)
            }
        case .friends:
            VStack(spacing: 0) {
                FriendCodeCard(code: model.friendProfile?.code)
                MenuList(model: model)
            }
        case .profile, .profileCovers:
            VStack(spacing: 0) {
                ProfileCard(photo: model.myPhoto, name: model.friendProfile?.name, code: model.friendProfile?.code,
                            song: model.player.current?.track)
                MenuList(model: model)
            }
        case .podcastEpisode:
            PodcastNowPlaying(model: model, podcast: model.podcast)
        case .podcasts:
            VStack(spacing: 0) {
                PodcastShelf(shows: model.podcastTop, focus: 0)
                MenuList(model: model)
            }
        case .podcastTop:
            VStack(spacing: 0) {
                PodcastShelf(shows: model.podcastTop, focus: model.selection) { model.scroll(by: $0) }
                MenuList(model: model)
            }
        case let .podcastShow(show):
            VStack(spacing: 0) {
                PodcastShowHeader(show: show, episodeCount: model.podcastEpisodes[show.id]?.count)
                MenuList(model: model)
            }
        case .liked where !model.likedList.isEmpty:
            CoverFlow(model: model)
        case .moods:
            MoodFlow(model: model)
        case .playlists:
            PlaylistFlow(model: model)
        case let .mood(id):
            if let mood = Mood.named(id) {
                VStack(spacing: 0) {
                    MoodHeader(mood: mood, playlist: model.moods.playlist, loading: model.moods.loading)
                    MenuList(model: model)
                }
            } else {
                MenuList(model: model)
            }
        default:
            MenuList(model: model)
        }
    }
}

struct TitleBar: View {
    let title: String
    /// On the home screen the Musie logo takes the centre; inside a menu the screen's name does.
    let isHome: Bool
    let state: PlaybackState
    let hasTrack: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: state == .playing ? "play.fill" : "pause.fill")
                .font(.system(size: 11, weight: .bold))
                .opacity(hasTrack ? 1 : 0)
                .frame(width: 28, alignment: .leading)
            Spacer(minLength: 0)
            if isHome {
                Text("musie")
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .tracking(-0.3)
                    .foregroundStyle(Theme.accentInk)
                    .accessibilityLabel("Musie")
            } else {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            // Mirrors the play indicator's width so the centre item is truly centred.
            Color.clear.frame(width: 28, height: 1)
        }
        .foregroundStyle(Theme.titleText)
        .padding(.horizontal, 14)
        .frame(height: Theme.titleBarHeight)
        .background(LinearGradient(colors: [Theme.titleBarTop, Theme.titleBarBottom], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.18)).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The title bar while a song plays and you're in a menu: a small live video, then the song and
/// artist, scrolling when they don't fit. Tapping it opens Now Playing.
struct NowPlayingBar: View {
    let pick: Pick
    @ObservedObject var player: PlayerController
    let showVideo: Bool
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                if showVideo {
                    YouTubePlayerView(webView: player.webView)
                        .frame(width: 46, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .allowsHitTesting(false)
                } else {
                    AlbumCover(url: player.album?.artworkURL ?? pick.track.thumbnailUrl.flatMap(URL.init(string:)), size: 26, corner: 5)
                }
                MarqueeText(title: player.album?.title ?? pick.track.title, artist: player.album?.artist ?? AlbumMatch.cleanArtist(pick.track.channel))
                    .frame(maxWidth: .infinity)
                Image(systemName: player.state == .playing ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 16)
            }
            .foregroundStyle(Theme.titleText)
            // Clear of the screen's rounded corners.
            .padding(.horizontal, 14)
            .frame(height: Theme.titleBarHeight + 8)
            .background(LinearGradient(colors: [Theme.titleBarTop, Theme.titleBarBottom], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.18)).frame(height: 0.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Now playing: \(player.album?.title ?? pick.track.title) by \(player.album?.artist ?? AlbumMatch.cleanArtist(pick.track.channel))")
        .accessibilityHint("Opens Now Playing")
    }
}

/// A square album cover that fills its box; a note on a gradient while it loads or when there's none.
struct AlbumCover: View {
    let url: URL?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Theme.coverPlaceholder)
            Image(systemName: "music.note")
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityLabel("Album cover")
    }
}

/// Song and artist on one line; scrolls slowly when it's wider than the bar.
struct MarqueeText: View {
    let title: String
    let artist: String
    @State private var textWidth: CGFloat = 0
    private let gap: CGFloat = 36
    private let speed: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let overflow = textWidth > geo.size.width
            TimelineView(.animation(paused: !overflow)) { context in
                let cycle = textWidth + gap
                let travelled = CGFloat(context.date.timeIntervalSinceReferenceDate) * speed
                HStack(spacing: gap) {
                    label.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    if overflow { label }
                }
                .offset(x: overflow && cycle > 0 ? -travelled.truncatingRemainder(dividingBy: cycle) : 0)
                .frame(width: geo.size.width, height: geo.size.height, alignment: overflow ? .leading : .center)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private var label: some View {
        (Text(title).font(.system(size: 14, weight: .bold)) + Text("  ·  \(artist)").font(.system(size: 14)))
            .lineLimit(1)
            .fixedSize()
    }
}

/// YouTube's official embedded player, kept visible (at least 200 pt tall) while a song is loaded.
/// The video above Now Playing. Settings turns it on and off, so it has no close button of its own.
struct PlayerDock: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        ZStack {
            YouTubePlayerView(webView: player.webView)
                .allowsHitTesting(false)
            // Until the video is actually playing, Musie's own cover sits over YouTube's (its big
            // red button and title bar never show). Tap anywhere to play or pause.
            if player.state != .playing {
                VideoCover(player: player)
                    .transition(.opacity)
            }
        }
        .frame(height: Theme.playerHeight)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.press()
            player.togglePlayPause()
        }
        .animation(.easeInOut(duration: 0.25), value: player.state == .playing)
        .accessibilityElement()
        .accessibilityLabel("Video")
        .accessibilityValue(player.state == .playing ? "Playing" : "Paused")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays or pauses")
    }
}

/// The song's cover, dimmed, with one round glyph in Musie's style: a spinner while it loads,
/// pause while paused, play before it has started.
struct VideoCover: View {
    @ObservedObject var player: PlayerController

    private var artwork: URL? {
        player.album?.artworkURL ?? player.current?.track.thumbnailUrl.flatMap(URL.init(string:))
    }

    var body: some View {
        ZStack {
            AsyncImage(url: artwork) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.black
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .blur(radius: 18)
            .overlay(Color.black.opacity(0.45))

            Group {
                switch player.state {
                case .loading, .buffering:
                    ProgressView().tint(.white).controlSize(.regular)
                case .paused:
                    Image(systemName: "pause.fill").font(.system(size: 24, weight: .bold))
                default:
                    Image(systemName: "play.fill").font(.system(size: 24, weight: .bold)).offset(x: 2)
                }
            }
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        }
        .accessibilityHidden(true)
    }
}

struct YouTubePlayerView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.isUserInteractionEnabled = false
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if webView.superview !== container { attach(to: container) }
    }

    private func attach(to container: UIView) {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// The scrolling menu. The wheel moves the highlight; rows can also be tapped directly.
struct MenuList: View {
    @ObservedObject var model: AppModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let rows = model.rows(for: model.screen)
        // A text field at the top stays pinned: the list scrolls under it, never past it.
        let pinned = rows.first?.isTextField == true
        VStack(spacing: 0) {
            if pinned, let field = rows.first {
                rowView(field, index: 0, selected: model.selection == 0)
                    .background(Theme.screen)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
                    .zIndex(1)
            }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()).filter { !pinned || $0.offset > 0 }, id: \.element.id) { index, row in
                        rowView(row, index: index, selected: index == model.selection)
                            .id(row.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.selection) { _, newValue in
                guard rows.indices.contains(newValue) else { return }
                if pinned && newValue == 0 {
                    // The field is pinned; bring the list back to its top instead.
                    if rows.count > 1 { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(rows[1].id, anchor: .top) } }
                    return
                }
                withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(rows[newValue].id) }
            }
        }
        }
        .onChange(of: model.textFocused) { _, focused in fieldFocused = focused }
        .onChange(of: fieldFocused) { _, focused in
            if model.textFocused != focused { model.textFocused = focused }
            // Coming back to a field that already holds a search: select it all, so typing starts a new one.
            if focused, !model.text.isEmpty {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                }
            }
        }
        .task(id: model.screen) {
            // Screens that open with the keyboard up: wait for the field to exist, then focus it.
            guard model.textFocused else { return }
            try? await Task.sleep(for: .milliseconds(120))
            fieldFocused = true
        }
    }

    private var fieldIcon: String {
        switch model.screen {
        case .addFriend: return "person.badge.plus"
        case .friendName: return "person"
        default: return "magnifyingglass"
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row, index: Int, selected: Bool) -> some View {
        if row.isTextField {
            HStack(spacing: 8) {
                Image(systemName: fieldIcon)
                    .foregroundStyle(selected ? .white : Theme.accentInk)
                TextField("", text: $model.text, prompt: Text(row.title).foregroundStyle(selected ? Color.white.opacity(0.8) : Theme.rowSubtext))
                    .focused($fieldFocused)
                    .submitLabel(model.screen == .search ? .go : .done)
                    .onSubmit { model.submitText() }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected ? .white : Theme.rowText)
                    .tint(selected ? .white : Theme.accentInk)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(model.screen == .addFriend ? .characters : (model.screen == .friendName ? .words : .sentences))
                if !model.text.isEmpty {
                    Button {
                        Haptics.select()
                        model.clearText()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(selected ? Color.white.opacity(0.75) : Theme.rowSubtext)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                    .padding(.trailing, -10)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: Theme.rowHeight)
            .background(selected ? AnyShapeStyle(Theme.selectionGradient) : AnyShapeStyle(Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { model.activate(index) }
        } else {
            Button {
                model.activate(index)
            } label: {
                RowView(row: row, selected: selected)
            }
            .buttonStyle(.plain)
            .disabled(row.action == nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
            // The heart is its own button on top of the row: tap it to unlike (or like again).
            .overlay(alignment: .trailing) {
                if let tap = row.trailingAction {
                    Button {
                        Haptics.select()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { tap() }
                    } label: {
                        Color.clear.frame(width: 52, height: Theme.rowHeight).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.trailing == .heart ? "Unlike \(row.title)" : "Like \(row.title) again")
                }
            }
            .contextMenu {
                if let title = row.removeTitle, let remove = row.removeAction ?? row.trailingAction {
                    Button(role: .destructive, action: remove) {
                        Label(title, systemImage: row.removeAction != nil ? "person.badge.minus" : "heart.slash")
                    }
                }
            }
        }
    }
}

struct RowView: View {
    let row: Row
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let friend = row.avatar {
                FriendRowPicture(friend: friend, size: 40)
                    .overlay(Circle().strokeBorder(friend.live ? Color.green : Color.clear, lineWidth: 2))
                    .accessibilityHidden(true)
            }
            if let icon = row.icon {
                // Same magnifier as the Search screen's field, pressed or not, so the row reads as a search bar.
                Image(systemName: icon)
                    .foregroundStyle(selected ? .white : Theme.accentInk)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected ? .white : Theme.rowText)
                    .lineLimit(row.action == nil ? 3 : 1)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Theme.rowSubtext)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(minHeight: Theme.rowHeight)
        .opacity(row.trailing == .heartOutline && !selected ? 0.5 : 1)
        // A friend who isn't listening right now is greyed out.
        .grayscale(idleFriend ? 1 : 0)
        .opacity(idleFriend ? 0.45 : 1)
        .background(selected ? AnyShapeStyle(Theme.selectionGradient) : AnyShapeStyle(Color.clear))
        .overlay(alignment: .bottom) {
            if !selected { Rectangle().fill(Theme.divider).frame(height: 0.5).padding(.leading, 12) }
        }
        .contentShape(Rectangle())
    }

    private var idleFriend: Bool {
        guard let friend = row.avatar, !selected else { return false }
        return !friend.live
    }

    @ViewBuilder
    private var trailing: some View {
        switch row.trailing {
        case .none:
            EmptyView()
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(selected ? .white : Theme.rowSubtext)
        case let .score(score):
            ScoreBadge(score: score, inverted: selected)
        case let .text(text):
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(selected ? .white : Theme.rowSubtext)
        case .heart, .heartOutline:
            Image(systemName: row.trailing == .heart ? "heart.fill" : "heart")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(selected ? .white : row.trailing == .heart ? Color.pink : Theme.rowSubtext)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
        case .spinner:
            ProgressView()
                .controlSize(.small)
                .tint(selected ? .white : Theme.rowSubtext)
                .accessibilityLabel("Loading")
        }
    }
}

/// A friend in the Friends list: their photo; with none, the cover of the song they're playing;
/// with neither, their initial on their two colours.
struct FriendRowPicture: View {
    let friend: FriendSnapshot
    let size: CGFloat

    var body: some View {
        if let photo = AvatarCache.image(for: friend) {
            FriendPhoto(friend: friend, photo: photo, size: size)
        } else if let art = friend.nowPlaying?.artworkUrl.flatMap(URL.init(string:)) {
            AsyncImage(url: art) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                FriendPhoto(friend: friend, photo: nil, size: size)
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
        } else {
            FriendPhoto(friend: friend, photo: nil, size: size)
        }
    }
}

struct ScoreBadge: View {
    let score: Int
    var inverted = false

    var body: some View {
        Text("\(score)")
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(inverted ? Theme.selectionBottom : .white)
            .frame(minWidth: 30, minHeight: 22)
            .padding(.horizontal, 2)
            .background(Capsule().fill(inverted ? Color.white : Theme.scoreColor(score)))
            .accessibilityLabel("Relevance \(score) out of 100")
    }
}

/// Below the docked player on Now Playing: title, progress, the pick's scorecard summary and what's next.
struct NowPlayingDetail: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: PlayerController
    /// Colours from the cover, which tint the whole screen.
    private var palette: AlbumPalette { player.palette ?? .neutral }

    @State private var repeatFlash: RepeatFlash.Shown?
    @State private var lastCoverTap = Date.distantPast

    /// One tap or a double tap both mean "repeat this song": a second tap straight after the first
    /// is the same gesture, not a change of mind.
    private func tapCover() {
        let now = Date()
        defer { lastCoverTap = now }
        guard now.timeIntervalSince(lastCoverTap) > 0.45 else { return }
        let on = withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { player.toggleRepeatOne() }
        Haptics.press()
        let shown = RepeatFlash.Shown(on: on)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) { repeatFlash = shown }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            if repeatFlash == shown { withAnimation(.easeOut(duration: 0.5)) { repeatFlash = nil } }
        }
    }

    private func coverBadge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(.black.opacity(0.55)))
            .padding(7)
    }

    private var artworkURL: URL? {
        player.album?.artworkURL ?? player.current?.track.thumbnailUrl.flatMap(URL.init(string:))
    }

    var body: some View {
        if let pick = player.current {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.settings.showVideo {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(player.album?.title ?? pick.track.title)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(2)
                                Text(player.album?.artist ?? AlbumMatch.cleanArtist(pick.track.channel))
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.subtext)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        // Like a music app: the album cover, then song, artist and album.
                        VStack(spacing: 3) {
                            AlbumCover(url: artworkURL, size: 176, corner: 12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(LinearGradient(colors: [palette.glow1, palette.glow2], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5)
                                )
                                .overlay(alignment: .bottomTrailing) {
                                    // One badge in the corner: repeat while the song is on repeat,
                                    // otherwise a heart if it's in Liked Songs. Repeat wins; the heart
                                    // fades back once repeat is off.
                                    let liked = player.current.map { model.likedIds.contains($0.id) } ?? false
                                    ZStack {
                                        if player.repeatOne {
                                            coverBadge("repeat.1").transition(.scale.combined(with: .opacity))
                                        } else if liked {
                                            coverBadge("heart.fill").transition(.scale.combined(with: .opacity))
                                        }
                                    }
                                    .animation(.spring(response: 0.32, dampingFraction: 0.75), value: player.repeatOne)
                                    .animation(.spring(response: 0.32, dampingFraction: 0.75), value: liked)
                                }
                                .overlay { RepeatFlash(flash: repeatFlash) }
                                .shadow(color: palette.glow1.opacity(0.55), radius: 26, y: 8)
                                .contentShape(Rectangle())
                                .onTapGesture { tapCover() }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityLabel(player.repeatOne ? "Album cover. Repeat is on"
                                    : (player.current.map { model.likedIds.contains($0.id) } ?? false) ? "Album cover. In Liked Songs" : "Album cover")
                                .accessibilityHint("Tap to repeat this song, or to stop repeating")
                                .padding(.bottom, 8)
                            Text(player.album?.title ?? pick.track.title)
                                .font(.system(size: 18, weight: .heavy))
                                .foregroundStyle(palette.text)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                            Text(player.album?.artist ?? AlbumMatch.cleanArtist(pick.track.channel))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                            if let album = player.album?.album, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.subtext)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    ProgressBar(current: player.currentTime, duration: player.duration, fill: LinearGradient(colors: [palette.accent, palette.glow1], startPoint: .leading, endPoint: .trailing))
                    if let name = player.queue.playlist {
                        // Playing a playlist: only its songs come next, in its order.
                        if let next = player.queue.playlistAhead.first {
                            UpNextLine(title: next.track.title)
                        } else {
                            Text("Last song in \(name)").font(.system(size: 12)).foregroundStyle(palette.subtext)
                                .frame(maxWidth: .infinity)
                        }
                    } else if let next = player.upNext {
                        UpNextLine(title: next.track.title)
                    } else if player.isRefilling {
                        Text("Finding the next pick…").font(.system(size: 12)).foregroundStyle(palette.subtext)
                            .frame(maxWidth: .infinity)
                    } else {
                        // Nothing left in the queue: the AI playlist carries on.
                        InspiredUpNext(inspired: model.inspired)
                    }
                    ScrubHint()
                    if let name = player.queue.playlist {
                        PlaylistSongsSection(name: name, songs: player.queue.playlistSongs, current: player.queue.currentIndex, accent: palette.accent) { pick in
                            model.playAhead(pick)
                        }
                        .padding(.top, 6)
                    } else {
                        InspiredSection(inspired: model.inspired, accent: palette.accent)
                            .padding(.top, 6)
                    }
                }
                .padding(12)
            }
            .scrollIndicators(.hidden)
            .background(AlbumBackdrop(palette: palette))
            // Light text on the dark, album-coloured screen, tinted with the cover's hue.
            .environment(\.colorScheme, .dark)
            .environment(\.ink, Ink(text: palette.text, subtext: palette.subtext))
            .animation(.easeInOut(duration: 1.2), value: player.palette)
            .onAppear { model.inspired.visible = true }
            .onDisappear { model.inspired.visible = false }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "music.note")
                    .font(.system(size: 28))
                Text("Nothing playing")
                    .font(.system(size: 15, weight: .semibold))
                Text("Press MENU and try Search")
                    .font(.system(size: 12))
            }
            .foregroundStyle(Theme.rowSubtext)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// "Inspired by": a playlist the AI curates from the song that's playing, with Apple's covers.
/// Tap a song to play it; the songs after it follow.
struct InspiredSection: View {
    @Environment(\.ink) private var ink
    @ObservedObject var inspired: InspiredModel
    var accent: Color = Theme.selectionBottom

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let list = inspired.playlist, !list.songs.isEmpty {
                if let failed = inspired.failed {
                    Text(failed).font(.system(size: 11)).foregroundStyle(.red)
                }
                // A song with no video to play is left out, not shown greyed out.
                let shown = Array(list.songs.enumerated()).filter { !inspired.unavailable.contains($0.offset) }
                VStack(spacing: 0) {
                    ForEach(shown, id: \.element.id) { i, song in
                        InspiredRow(
                            number: i + 1,
                            song: song,
                            isPlaying: inspired.playingIndex == i,
                            isStarting: inspired.starting == i,
                            isUnavailable: false,
                            accent: accent
                        ) {
                            Haptics.select()
                            inspired.play(at: i)
                        }
                        if i != shown.last?.offset {
                            Divider().overlay(Theme.divider).padding(.leading, 52)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.3), value: inspired.unavailable)
            } else if inspired.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(accent)
                    Text("Curating a playlist from this song…")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.subtext)
                }
                SkeletonRows(accent: accent)
            } else if let failed = inspired.failed {
                Text(failed).font(.system(size: 12)).foregroundStyle(ink.subtext)
                Button("Try again") { inspired.refresh() }
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Scroll the wheel to scrub", centred, shown only the first time Now Playing opens, then faded out.
struct ScrubHint: View {
    @Environment(\.ink) private var ink
    @AppStorage("seenScrubHint") private var seen = false
    @State private var visible = false
    /// Shown on this visit: kept in the layout while it fades so nothing jumps.
    @State private var showing = false

    var body: some View {
        Group {
            if showing {
                Text("Scroll the wheel to scrub · centre for song info")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.subtext)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .opacity(visible ? 1 : 0)
            }
        }
        .task {
            guard !seen else { return }
            seen = true
            showing = true
            withAnimation(.easeIn(duration: 0.3)) { visible = true }
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.easeOut(duration: 0.8)) { visible = false }
            try? await Task.sleep(for: .seconds(0.8))
            withAnimation(.easeInOut(duration: 0.3)) { showing = false }
        }
    }
}

/// Placeholder rows while the playlist is curated. See-through white (added light, so the cover's
/// colours behind show through on any song) with a soft shimmer of the song's accent passing over.
struct SkeletonRows: View {
    var accent: Color
    var count = 5
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 5).frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: 130, height: 9)
                        Capsule().frame(width: 80, height: 8)
                    }
                }
            }
        }
        .foregroundStyle(.white.opacity(0.08))
        .overlay {
            // The shimmer, clipped to the block shapes.
            GeometryReader { geo in
                LinearGradient(colors: [.clear, accent.opacity(0.28), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.6)
                    .offset(x: phase * geo.size.width)
            }
            .mask {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<count, id: \.self) { _ in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 5).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 6) {
                                Capsule().frame(width: 130, height: 9)
                                Capsule().frame(width: 80, height: 8)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .blendMode(.plusLighter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1.2 }
        }
        .accessibilityHidden(true)
    }
}

/// Playing a playlist: all its songs, in order. Songs already played stay listed above (dimmed), the
/// one playing is highlighted, and any of them plays again with a tap, so going back never means
/// pressing previous over and over.
struct PlaylistSongsSection: View {
    @Environment(\.ink) private var ink
    let name: String
    let songs: [Pick]
    let current: Int?
    var accent: Color = Theme.selectionBottom
    let play: (Pick) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let current, songs.indices.contains(current) {
                    Text("\(current + 1) of \(songs.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(ink.subtext)
                }
            }
            .padding(.bottom, 4)
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, pick in
                let playing = i == current
                let played = current.map { i < $0 } ?? false
                let next = current.map { i == $0 + 1 } ?? false
                Button { play(pick) } label: {
                    HStack(spacing: 10) {
                        Text("\(i + 1)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(playing ? accent : ink.subtext.opacity(0.8))
                            .frame(width: 20)
                        AlbumCover(url: pick.track.thumbnailUrl.flatMap(URL.init(string:)), size: 40, corner: 5)
                            .frame(width: 40, height: 40)
                            .opacity(played ? 0.55 : 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pick.track.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ink.text.opacity(played ? 0.55 : 1))
                                .lineLimit(1)
                            Text(AlbumMatch.cleanArtist(pick.track.channel))
                                .font(.system(size: 11))
                                .foregroundStyle(ink.subtext.opacity(played ? 0.7 : 1))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if playing || next {
                            Text(playing ? "PLAYING" : "NEXT")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(accent)
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .background {
                        if playing { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.18)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pick.track.title) by \(AlbumMatch.cleanArtist(pick.track.channel))\(playing ? ", playing" : played ? ", played" : next ? ", next" : "")")
            }
        }
        .padding(.horizontal, -6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Up next" when the queue is used up: the playlist song that will play.
struct InspiredUpNext: View {
    @ObservedObject var inspired: InspiredModel

    var body: some View {
        if let song = inspired.nextSong {
            UpNextLine(title: song.title)
        }
    }
}

/// "Up next  <song>", centred like the playlist header below it.
struct UpNextLine: View {
    @Environment(\.ink) private var ink
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text("Up next")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ink.subtext)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ink.text)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

struct InspiredRow: View {
    @Environment(\.ink) private var ink
    let number: Int
    let song: InspiredSong
    let isPlaying: Bool
    let isStarting: Bool
    let isUnavailable: Bool
    var accent: Color = Theme.selectionBottom
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    AlbumCover(url: song.artworkUrl.flatMap(URL.init(string:)), size: 40, corner: 5)
                    if isPlaying || isStarting {
                        RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.45))
                        if isStarting {
                            ProgressView().tint(.white).controlSize(.small)
                        } else {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isPlaying ? accent : ink.text)
                        .lineLimit(1)
                    Text([song.artist, song.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(ink.subtext)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .opacity(isUnavailable ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isUnavailable)
        .accessibilityLabel("\(song.title) by \(song.artist)")
        .accessibilityHint("Plays this song, then the rest of the playlist")
    }
}

/// The Now Playing backdrop: a dark ground lit by the cover's colours, a main glow from the top and
/// softer ones from the bottom corners.
struct AlbumBackdrop: View {
    let palette: AlbumPalette

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                palette.base
                RadialGradient(colors: [palette.glow1.opacity(0.85), palette.glow1.opacity(0)], center: UnitPoint(x: 0.5, y: -0.05), startRadius: 0, endRadius: max(w, h) * 0.62)
                RadialGradient(colors: [palette.glow2.opacity(0.5), palette.glow2.opacity(0)], center: UnitPoint(x: 1.05, y: 0.72), startRadius: 0, endRadius: w * 0.85)
                RadialGradient(colors: [palette.glow3.opacity(0.45), palette.glow3.opacity(0)], center: UnitPoint(x: -0.05, y: 1.02), startRadius: 0, endRadius: w * 0.8)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ProgressBar: View {
    @Environment(\.ink) private var ink
    let current: Double
    let duration: Double
    var fill = Theme.selectionGradient

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { geo in
                let fraction = duration > 0 ? min(1, max(0, current / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(fill).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 6)
            HStack {
                Text(Format.duration(current))
                Spacer()
                Text("-" + Format.duration(max(0, duration - current)))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(ink.subtext)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Format.duration(current)) of \(Format.duration(duration))")
    }
}

/// The relevance ring at the top of a pick's scorecard.
struct ScorecardHeader: View {
    let pick: Pick

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.selectionGradient))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(pick.track.channel)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.accentInk)
                    .lineLimit(1)
                Text(pick.track.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.rowText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }
}

/// Top of Identify Song: pulsing rings while Shazam listens, the cover and name once it knows.
struct IdentifyHeader: View {
    let state: IdentifyState
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if case let .matched(song) = state, let url = song.artworkURL {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        badge
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    if state == .listening {
                        ForEach(0..<2) { i in
                            Circle()
                                .stroke(Theme.accentInk.opacity(0.5), lineWidth: 2)
                                .frame(width: 64, height: 64)
                                .scaleEffect(pulse ? 1.6 : 1)
                                .opacity(pulse ? 0 : 0.8)
                                .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false).delay(Double(i) * 0.7), value: pulse)
                        }
                    }
                    badge
                }
            }
            .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 3) {
                switch state {
                case .listening:
                    Text("Listening…").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.rowText)
                    Text("Shazam is recognising the music").font(.system(size: 13)).foregroundStyle(Theme.rowSubtext)
                case let .matched(song):
                    Text(song.artist).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accentInk).lineLimit(1)
                    Text(song.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.rowText).lineLimit(2)
                case let .failed(message):
                    Text(message == IdentifyError.noMatch.errorDescription ? "No match" : "Shazam unavailable")
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.rowText)
                    Text(message).font(.system(size: 13)).foregroundStyle(Theme.rowSubtext).lineLimit(3)
                case .idle:
                    Text("Identify Song").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.rowText)
                    Text("Powered by Shazam").font(.system(size: 13)).foregroundStyle(Theme.rowSubtext)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
        .onChange(of: state == .listening, initial: true) { _, on in
            pulse = false
            if on { DispatchQueue.main.async { pulse = true } }
        }
    }

    private var badge: some View {
        Image(systemName: "shazam.logo.fill")
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(Circle().fill(Theme.selectionGradient))
            .symbolEffect(.pulse, isActive: state == .listening)
            .accessibilityHidden(true)
    }
}

/// A one-line loading strip under the title bar. It never covers what's on screen.
struct BusyStrip: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().tint(Theme.accentInk).controlSize(.small)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.rowText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.05))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.1)).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct ToastView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: PlayerController

    var body: some View {
        let message = model.toast ?? player.notice
        Group {
            if let message {
                let undoable = model.undoablePlaylist != nil && model.toast == message
                HStack(spacing: 10) {
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if undoable {
                        Button { model.undoDelete() } label: {
                            Text("Undo")
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundStyle(Color(red: 0.16, green: 0.07, blue: 0.03))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 32)
                                .background(Capsule().fill(Color(red: 1, green: 0.71, blue: 0.54)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Undo delete")
                    }
                }
                    .padding(.leading, 12)
                    .padding(.trailing, undoable ? 5 : 12)
                    .padding(.vertical, undoable ? 5 : 8)
                    .background(Capsule().fill(Color.black.opacity(0.8)))
                    .padding(8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: message) {
                        // Undo stays up as long as the delete waits for it.
                        try? await Task.sleep(for: undoable ? model.undoWindow : .seconds(3))
                        if model.toast == message { model.toast = nil }
                        if player.notice == message { player.notice = nil }
                    }
                    .onTapGesture {
                        model.toast = nil
                        player.notice = nil
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: message)
    }
}


/// The repeat icon that pops up in the middle of the album cover after a tap, then fades away.
struct RepeatFlash: View {
    struct Shown: Equatable {
        let on: Bool
        let id = UUID()
    }

    let flash: Shown?

    var body: some View {
        if let flash {
            VStack(spacing: 6) {
                Image(systemName: flash.on ? "repeat.1" : "repeat")
                    .font(.system(size: 30, weight: .semibold))
                    .overlay {
                        if !flash.on {
                            // A slash through the icon: repeat is off.
                            Capsule().frame(width: 3, height: 40).rotationEffect(.degrees(-45))
                        }
                    }
                Text(flash.on ? "Repeat" : "Repeat off")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(width: 96, height: 96)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .dark)
            .transition(.scale(scale: 0.7).combined(with: .opacity))
            .id(flash.id)
            .accessibilityHidden(true)
        }
    }
}

/// Liked Songs as Cover Flow: the album covers stand in a row, the centre one flat and lit, its
/// neighbours turned in and stacked, each with a reflection. The wheel (or a swipe) flips through
/// them, the centre button plays, and the backdrop takes the centre cover's colours.
struct CoverFlow: View {
    @ObservedObject var model: AppModel
    @State private var covers: [String: URL] = [:]
    @State private var palette: AlbumPalette?
    @State private var dragSteps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [LikeItem] { model.likedList }
    private var centre: Int { min(max(0, model.selection), max(0, items.count - 1)) }

    private func coverURL(_ item: LikeItem) -> URL? {
        covers[item.track.videoId] ?? item.track.thumbnailUrl.flatMap(URL.init(string:))
    }

    var body: some View {
        let rows = model.rows(for: .liked)
        let ink = palette ?? .neutral
        GeometryReader { geo in
            // The cover, its reflection and the caption sit as one group in the middle of the screen.
            let side = min(geo.size.width * 0.62, geo.size.height * 0.5)
            VStack(spacing: 12) {
                ZStack(alignment: .top) {
                    ForEach(Array(items.enumerated()), id: \.element.track.videoId) { i, item in
                        let d = i - centre
                        if abs(d) <= 4 {
                            cover(item, offset: d, side: side, width: geo.size.width, row: rows.indices.contains(i) ? rows[i] : nil, index: i)
                        }
                    }
                }
                .frame(width: geo.size.width, height: side * 1.33, alignment: .top)
                .contentShape(Rectangle())
                .gesture(swipe(side: side))
                caption(rows: rows, ink: ink)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(AlbumBackdrop(palette: ink))
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: centre)
        .animation(.easeInOut(duration: 0.9), value: palette)
        .task(id: Set(window.map(\.track.videoId))) { await loadCovers() }
        .task(id: items.indices.contains(centre) ? coverURL(items[centre]) : nil) {
            guard items.indices.contains(centre), let url = coverURL(items[centre]) else { return }
            if let found = await PaletteLookup.shared.palette(for: url) { palette = found }
        }
    }

    /// The covers near the centre, worth fetching album art for.
    private var window: ArraySlice<LikeItem> {
        guard !items.isEmpty else { return [] }
        return items[max(0, centre - 4)...min(items.count - 1, centre + 4)]
    }

    private func loadCovers() async {
        for item in window where covers[item.track.videoId] == nil {
            if let art = await AlbumLookup.shared.info(for: item.track)?.artworkURL {
                covers[item.track.videoId] = art
            }
        }
    }

    @ViewBuilder
    private func cover(_ item: LikeItem, offset d: Int, side: CGFloat, width: CGFloat, row: Row?, index: Int) -> some View {
        let sign = CGFloat(d.signum())
        let distance = CGFloat(abs(d))
        let x = d == 0 ? 0 : sign * (side * 0.62 + (distance - 1) * side * 0.24)
        let url = coverURL(item)
        Button {
            Haptics.select()
            model.activate(index)
        } label: {
            VStack(spacing: 2) {
                AlbumCover(url: url, size: side, corner: 4)
                AlbumCover(url: url, size: side, corner: 4)
                    .scaleEffect(x: 1, y: -1)
                    .frame(width: side, height: side * 0.32, alignment: .top)
                    .clipped()
                    .mask(LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            .shadow(color: .black.opacity(d == 0 ? 0.35 : 0.2), radius: 14, y: 10)
        }
        .buttonStyle(.plain)
        .rotation3DEffect(.degrees(Double(-sign) * 62), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.55)
        .scaleEffect(d == 0 ? 1 : 0.84)
        .brightness(d == 0 ? 0 : -min(0.45, 0.16 + Double(distance) * 0.07))
        .offset(x: x)
        .zIndex(Double(-abs(d)))
        .accessibilityLabel("\(item.track.title), \(item.track.channel)")
        .accessibilityHint("Plays this song")
        .accessibilityAddTraits(d == 0 ? .isSelected : [])
        .contextMenu {
            if let row, let title = row.removeTitle, let remove = row.trailingAction {
                Button(role: .destructive, action: remove) { Label(title, systemImage: "heart.slash") }
            }
        }
    }

    @ViewBuilder
    private func caption(rows: [Row], ink: AlbumPalette) -> some View {
        if items.indices.contains(centre) {
            let item = items[centre]
            let row = rows.indices.contains(centre) ? rows[centre] : nil
            let liked = row?.trailing != .heartOutline
            HStack(spacing: 10) {
                Color.clear.frame(width: 36, height: 36)
                VStack(spacing: 3) {
                    Text(item.track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ink.text)
                        .lineLimit(1)
                    Text(item.track.channel)
                        .font(.system(size: 13))
                        .foregroundStyle(ink.subtext)
                        .lineLimit(1)
                    Text("\(centre + 1) of \(items.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(ink.subtext.opacity(0.8))
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .id(item.track.videoId)
                .transition(.opacity)
                Button {
                    Haptics.select()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { row?.trailingAction?() }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(ink.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? "Unlike \(item.track.title)" : "Like \(item.track.title) again")
            }
            .padding(.horizontal, 14)
        }
    }

    /// A swipe flips covers, about one per cover-width-fifth dragged.
    private func swipe(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let steps = Int((-value.translation.width / (side * 0.3)).rounded(.towardZero))
                if steps != dragSteps {
                    model.scroll(by: steps - dragSteps)
                    dragSteps = steps
                }
            }
            .onEnded { _ in dragSteps = 0 }
    }
}
