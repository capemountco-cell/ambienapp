import SwiftUI

/// The moods as Cover Flow: gradient cards stand in a row, the centre one flat and lit, its
/// neighbours turned in, each with a reflection. The wheel (or a swipe) flips through them, the
/// centre button opens the mood, and the screen behind takes the centre mood's colours.
struct MoodFlow: View {
    @ObservedObject var model: AppModel
    @State private var dragSteps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let moods = Mood.all
    private var centre: Int { min(max(0, model.selection), moods.count - 1) }

    var body: some View {
        let mood = moods[centre]
        GeometryReader { geo in
            let side = min(geo.size.width * 0.56, geo.size.height * 0.5)
            VStack(spacing: 14) {
                ZStack(alignment: .top) {
                    ForEach(Array(moods.enumerated()), id: \.element.id) { i, m in
                        let d = i - centre
                        if abs(d) <= 4 { card(m, offset: d, side: side, index: i) }
                    }
                }
                .frame(width: geo.size.width, height: side * 1.33, alignment: .top)
                .contentShape(Rectangle())
                .gesture(swipe(side: side))
                VStack(spacing: 3) {
                    Text(mood.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    Text(mood.tagline)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("\(centre + 1) of \(moods.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 2)
                }
                .id(mood.id)
                .transition(.opacity)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background {
            ZStack {
                Color.black
                LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(0.45)
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
            .animation(.easeInOut(duration: 0.6), value: mood.id)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: centre)
    }

    @ViewBuilder
    private func card(_ m: Mood, offset d: Int, side: CGFloat, index: Int) -> some View {
        let sign = CGFloat(d.signum())
        let distance = CGFloat(abs(d))
        let x = d == 0 ? 0 : sign * (side * 0.62 + (distance - 1) * side * 0.24)
        Button {
            Haptics.select()
            model.activate(index)
        } label: {
            VStack(spacing: 2) {
                MoodCard(mood: m, side: side)
                MoodCard(mood: m, side: side)
                    .scaleEffect(x: 1, y: -1)
                    .frame(width: side, height: side * 0.32, alignment: .top)
                    .clipped()
                    .mask(LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            .shadow(color: .black.opacity(d == 0 ? 0.4 : 0.2), radius: 14, y: 10)
        }
        .buttonStyle(.plain)
        .rotation3DEffect(.degrees(Double(-sign) * 62), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.55)
        .scaleEffect(d == 0 ? 1 : 0.84)
        .brightness(d == 0 ? 0 : -min(0.45, 0.16 + Double(distance) * 0.07))
        .offset(x: x)
        .zIndex(Double(-abs(d)))
        .accessibilityLabel("\(m.name) mood, \(m.tagline)")
        .accessibilityHint("Opens a playlist for this mood")
        .accessibilityAddTraits(d == 0 ? .isSelected : [])
    }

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

/// A mood's square card: its gradient, a soft glow, its symbol and name.
struct MoodCard: View {
    let mood: Mood
    let side: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.35), .clear], center: .topTrailing, startRadius: 0, endRadius: side * 0.8)
            Image(systemName: mood.symbol)
                .font(.system(size: side * 0.3, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: -side * 0.06)
            Text(mood.name.uppercased())
                .font(.system(size: max(11, side * 0.09), weight: .heavy))
                .tracking(1.2)
                .foregroundStyle(.white)
                .padding(side * 0.07)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The top of a mood's playlist: its gradient, name, the AI's playlist name and brief.
struct MoodHeader: View {
    let mood: Mood
    let playlist: MoodPlaylist?
    let loading: Bool

    var body: some View {
        HStack(spacing: 12) {
            MoodCard(mood: mood, side: 64)
                .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(mood.name.uppercased())
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.85))
                Text(playlist?.name ?? (loading ? "Curating…" : mood.tagline))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let brief = playlist?.brief, !brief.isEmpty {
                    Text(brief)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                } else if loading {
                    ProgressView().tint(.white).controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .animation(.easeInOut(duration: 0.3), value: playlist)
    }
}

/// Playlists as Cover Flow: the first two covers make a playlist (from a mood, from your likes),
/// then the playlists, newest first. It opens on the newest, tagged NEW, and the songs of the
/// centre playlist are listed under it. The wheel flips covers, the centre button opens one.
struct PlaylistFlow: View {
    @ObservedObject var model: AppModel
    @State private var dragSteps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Cover: Identifiable {
        let id: String
        let title: String
        let caption: String
        let symbol: String
        let colors: [Color]
        var isNew = false
        var art: [URL] = []
        var isPlaylist: Bool { id != "new" && id != "auto" }
    }

    private static let peach = Color(red: 1, green: 0.71, blue: 0.54)

    private static let palettes: [[Color]] = [
        [Color(red: 0.17, green: 0.25, blue: 0.56), Color(red: 0.06, green: 0.08, blue: 0.19)],
        [Color(red: 0.48, green: 0.18, blue: 0.56), Color(red: 0.16, green: 0.06, blue: 0.20)],
        [Color(red: 0.88, green: 0.44, blue: 0.23), Color(red: 0.48, green: 0.14, blue: 0.06)],
        [Color(red: 0.12, green: 0.48, blue: 0.46), Color(red: 0.04, green: 0.17, blue: 0.16)],
        [Color(red: 0.56, green: 0.42, blue: 0.17), Color(red: 0.19, green: 0.13, blue: 0.05)],
    ]

    private var covers: [Cover] {
        var list = [
            Cover(id: "new", title: "New Playlist from a Mood", caption: "Type a vibe, get new songs", symbol: "plus",
                  colors: [Color(white: 0.44), Color(white: 0.23)]),
            Cover(id: "auto", title: "Auto Playlist from My Likes", caption: "Musie builds one from what you love", symbol: "heart.fill",
                  colors: [Color(red: 0.76, green: 0.27, blue: 0.42), Color(red: 0.42, green: 0.12, blue: 0.24)]),
        ]
        for p in model.playlists {
            let isNew = p.id == model.newPlaylistId
            let art = (model.playlistDetails[p.id]?.items ?? []).prefix(4).compactMap { $0.track.thumbnailUrl.flatMap(URL.init(string:)) }
            let hash = p.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            list.append(Cover(id: p.id, title: p.name,
                              caption: isNew ? "Just made · \(p.trackCount) songs" : "\(p.trackCount) songs\(p.isGenerated ? " · AI playlist" : "")",
                              symbol: "music.note.list", colors: Self.palettes[hash % Self.palettes.count], isNew: isNew, art: art))
        }
        return list
    }

    var body: some View {
        let all = covers
        let centre = min(max(0, model.selection), all.count - 1)
        let current = all[centre]
        GeometryReader { geo in
            let side = min(geo.size.width * 0.44, geo.size.height * 0.3)
            VStack(spacing: 10) {
                ZStack(alignment: .top) {
                    ForEach(Array(all.enumerated()), id: \.element.id) { i, c in
                        let d = i - centre
                        if abs(d) <= 4 { card(c, offset: d, side: side, index: i) }
                    }
                }
                .frame(width: geo.size.width, height: side + 26, alignment: .top)
                .padding(.top, 14)
                .contentShape(Rectangle())
                .gesture(swipe(side: side))
                VStack(spacing: 3) {
                    Text(current.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(model.holdingDelete ? "Keep holding to delete…" : current.caption)
                        .font(.system(size: 13, weight: current.isNew || model.holdingDelete ? .semibold : .regular))
                        .foregroundStyle(current.isNew || model.holdingDelete ? Self.peach : .white.opacity(0.7))
                        .lineLimit(1)
                    if current.isPlaylist, !model.holdingDelete {
                        Text("Hold centre to delete")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .padding(.horizontal, 14)
                .id(current.id)
                .transition(.opacity)
                songs(for: current)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .background {
            ZStack {
                Color.black
                LinearGradient(colors: current.colors, startPoint: .topLeading, endPoint: .bottomTrailing).opacity(0.5)
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            }
            .animation(.easeInOut(duration: 0.6), value: current.id)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: centre)
        .task(id: model.centredPlaylist?.id) {
            guard let id = model.centredPlaylist?.id else { return }
            await model.loadPlaylistDetail(id)
        }
    }

    @ViewBuilder
    private func songs(for c: Cover) -> some View {
        let detail = model.playlistDetails[c.id]
        VStack(spacing: 0) {
            if c.id == "new" || c.id == "auto" {
                hint("Press the centre button to start")
            } else if let detail {
                ForEach(Array(detail.items.prefix(12).enumerated()), id: \.offset) { _, pick in
                    HStack(spacing: 10) {
                        AlbumCover(url: pick.track.thumbnailUrl.flatMap(URL.init(string:)), size: 34, corner: 4)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pick.track.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(pick.track.channel)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.06)).frame(height: 0.5) }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(.white).controlSize(.small)
                    Text("Loading songs…").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.28))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5) }
        .clipped()
        .id(c.id)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.65))
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
    }

    @ViewBuilder
    private func card(_ c: Cover, offset d: Int, side: CGFloat, index: Int) -> some View {
        let sign = CGFloat(d.signum())
        let distance = CGFloat(abs(d))
        let x = d == 0 ? 0 : sign * (side * 0.66 + (distance - 1) * side * 0.24)
        Button {
            Haptics.select()
            model.activate(index)
        } label: {
            ZStack(alignment: .topTrailing) {
                face(c, side: side)
                if c.isNew {
                    Text("NEW")
                        .font(.system(size: 10, weight: .heavy))
                        .tracking(0.8)
                        .foregroundStyle(Color(red: 0.16, green: 0.07, blue: 0.03))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color(red: 1, green: 0.62, blue: 0.42)))
                        .offset(x: 6, y: -8)
                }
            }
            .shadow(color: .black.opacity(d == 0 ? 0.45 : 0.2), radius: 12, y: 8)
            .scaleEffect(d == 0 && model.holdingDelete ? 0.94 : 1)
            .overlay {
                // Holding the centre button: a ring fills round the cover, and when it closes the playlist goes.
                if d == 0, c.isPlaylist {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .trim(from: 0, to: model.holdingDelete ? 1 : 0)
                        .stroke(Self.peach, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .padding(-7)
                        .animation(model.holdingDelete ? .linear(duration: ClickWheel.holdSelectDuration) : .easeOut(duration: 0.2), value: model.holdingDelete)
                        .accessibilityHidden(true)
                }
            }
            .animation(model.holdingDelete ? .linear(duration: ClickWheel.holdSelectDuration) : .easeOut(duration: 0.2), value: model.holdingDelete)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if c.isPlaylist {
                Button(role: .destructive) {
                    model.activateSelection(index)
                    model.deleteCentredPlaylist()
                } label: { Label("Delete Playlist", systemImage: "trash") }
            }
        }
        .rotation3DEffect(.degrees(Double(-sign) * 62), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.55)
        .scaleEffect(d == 0 ? 1 : 0.82)
        .brightness(d == 0 ? 0 : -min(0.45, 0.16 + Double(distance) * 0.07))
        .offset(x: x)
        .zIndex(Double(-abs(d)))
        .accessibilityLabel(c.isNew ? "\(c.title), new, \(c.caption)" : "\(c.title), \(c.caption)")
        .accessibilityAction(named: "Delete Playlist") {
            guard c.isPlaylist else { return }
            model.activateSelection(index)
            model.deleteCentredPlaylist()
        }
        .accessibilityAddTraits(d == 0 ? .isSelected : [])
    }

    /// A playlist's cover: four of its songs' covers once known, else its colours and name.
    @ViewBuilder
    private func face(_ c: Cover, side: CGFloat) -> some View {
        if c.art.count >= 4 {
            let half = side / 2
            VStack(spacing: 0) {
                HStack(spacing: 0) { AlbumCover(url: c.art[0], size: half, corner: 0); AlbumCover(url: c.art[1], size: half, corner: 0) }
                HStack(spacing: 0) { AlbumCover(url: c.art[2], size: half, corner: 0); AlbumCover(url: c.art[3], size: half, corner: 0) }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: c.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: c.symbol)
                    .font(.system(size: side * 0.28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: -side * 0.08)
                Text(c.title.replacingOccurrences(of: "Your Mix: ", with: "").uppercased())
                    .font(.system(size: max(10, side * 0.085), weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(side * 0.07)
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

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
