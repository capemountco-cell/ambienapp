import SwiftUI

/// Podcasts gets a plum tint of its own, so it reads as its own corner of Musie.
enum PodcastTheme {
    static let deep = Color(red: 0.16, green: 0.10, blue: 0.21)
    static let mid = Color(red: 0.24, green: 0.15, blue: 0.31)
    static let accent = Color(red: 0.85, green: 0.72, blue: 0.94)
    static let soft = Color(red: 0.80, green: 0.75, blue: 0.85)
}

/// Apple's Top Shows in the same Cover Flow as Liked Songs, just smaller: the centre cover flat and
/// lit, its neighbours turned in and stacked, each with a reflection, and the backdrop taking the
/// centre cover's colours as you pass through them. On Top Shows it follows the highlighted row (the
/// wheel flips covers, and so does a swipe); elsewhere it shows the chart's #1.
struct PodcastShelf: View {
    let shows: [PodcastShow]
    let focus: Int
    /// A swipe across the covers moves the highlight this many rows; nil where it can't.
    var onSwipe: ((Int) -> Void)? = nil

    @State private var palette: AlbumPalette?
    @State private var dragSteps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let side: CGFloat = 96

    var body: some View {
        let ink = palette ?? .neutral
        ZStack(alignment: .bottom) {
            AlbumBackdrop(palette: ink)
            if shows.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(ink.text).controlSize(.small)
                    Text("Loading Top Shows…").font(.system(size: 12, weight: .medium)).foregroundStyle(ink.subtext)
                }
                .frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    covers
                    caption(ink)
                }
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(height: 206)
        .clipped()
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: current)
        .animation(.easeInOut(duration: 0.9), value: palette)
        .task(id: shows.indices.contains(current) ? shows[current].artwork : nil) {
            guard shows.indices.contains(current), let url = shows[current].artwork else { return }
            if let found = await PaletteLookup.shared.palette(for: url) { palette = found }
        }
    }

    private var current: Int { min(max(0, focus), max(0, shows.count - 1)) }

    private var covers: some View {
        ZStack(alignment: .top) {
            ForEach(Array(shows.enumerated()), id: \.element.id) { i, show in
                let d = i - current
                if abs(d) <= 4 { cover(show, offset: d) }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: side * 1.32, alignment: .top)
        .contentShape(Rectangle())
        .gesture(swipe)
        .accessibilityHidden(true)
    }

    private func cover(_ show: PodcastShow, offset d: Int) -> some View {
        let sign = CGFloat(d.signum())
        let distance = CGFloat(abs(d))
        let x = d == 0 ? 0 : sign * (side * 0.62 + (distance - 1) * side * 0.24)
        return VStack(spacing: 2) {
            AlbumCover(url: show.artwork, size: side, corner: 4)
            AlbumCover(url: show.artwork, size: side, corner: 4)
                .scaleEffect(x: 1, y: -1)
                .frame(width: side, height: side * 0.3, alignment: .top)
                .clipped()
                .mask(LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom))
        }
        .shadow(color: .black.opacity(d == 0 ? 0.35 : 0.2), radius: 10, y: 7)
        .rotation3DEffect(.degrees(Double(-sign) * 62), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.55)
        .scaleEffect(d == 0 ? 1 : 0.84)
        .brightness(d == 0 ? 0 : -min(0.45, 0.16 + Double(distance) * 0.07))
        .offset(x: x)
        .zIndex(Double(-abs(d)))
    }

    private func caption(_ ink: AlbumPalette) -> some View {
        let show = shows[current]
        return VStack(spacing: 1) {
            Text("#\(current + 1) · \(show.name)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink.text)
                .lineLimit(1)
            Text(show.genre.map { "\($0) · Apple Podcasts chart" } ?? "Top Shows · Apple Podcasts chart")
                .font(.system(size: 11))
                .foregroundStyle(ink.subtext)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .id(show.id)
        .transition(.opacity)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard let onSwipe else { return }
                let steps = Int((-value.translation.width / (side * 0.3)).rounded(.towardZero))
                if steps != dragSteps {
                    onSwipe(steps - dragSteps)
                    dragSteps = steps
                }
            }
            .onEnded { _ in dragSteps = 0 }
    }
}

struct PodcastShowHeader: View {
    let show: PodcastShow
    let episodeCount: Int?

    var body: some View {
        HStack(spacing: 12) {
            AlbumCover(url: show.artwork, size: 72, corner: 7)
                .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(show.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.rowText)
                    .lineLimit(2)
                Text(show.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.rowSubtext)
                    .lineLimit(1)
                Text([show.genre, episodeCount.map { "\($0) episodes" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.rowSubtext)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(LinearGradient(colors: [PodcastTheme.accent.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}

/// The episode playing: cover, a waveform you scrub with the wheel, and skip/speed buttons.
struct PodcastNowPlaying: View {
    @ObservedObject var model: AppModel
    @ObservedObject var podcast: PodcastPlayer

    private let barCount = 44

    private var ink: AlbumPalette? { podcast.palette }
    private var accent: Color { ink?.accent ?? PodcastTheme.accent }
    private var soft: Color { ink?.subtext ?? PodcastTheme.soft }

    /// Like the Liked bar on a song: shows whether the show is in My Shows. The centre button
    /// follows or unfollows it.
    private var followBar: some View {
        let following = model.followingShowPlaying
        return Button { if let show = model.showPlaying { model.toggleFollow(show) } } label: {
            HStack {
                Text(following ? "Following" : "Press center to follow")
                    .font(.system(size: following ? 16 : 13, weight: following ? .bold : .medium))
                    .foregroundStyle(following ? .white : soft)
                Spacer()
                Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 8).fill(following ? Color.black.opacity(0.55) : Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(following ? "Following. Unfollow this show" : "Follow this show")
        .animation(.easeInOut(duration: 0.2), value: following)
    }

    var body: some View {
        if let e = podcast.episode {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        AlbumCover(url: e.artwork, size: 104, corner: 8)
                            .shadow(color: .black.opacity(0.45), radius: 9, y: 5)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.showName.uppercased())
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(accent)
                                .lineLimit(1)
                            Text(e.title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(3)
                            if let date = PodcastFormat.date(e.releaseDate) {
                                Text(date).font(.system(size: 11)).foregroundStyle(soft)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    followBar
                    waveform
                    HStack {
                        Text(PodcastFormat.clock(podcast.elapsed))
                        Spacer()
                        Text(podcast.isPlaying ? "Playing" : "Paused")
                        Spacer()
                        Text(podcast.duration > 0 ? "-" + PodcastFormat.clock(podcast.duration - podcast.elapsed) : "--:--")
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(soft)
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        pill("gobackward.15", label: "Back 15 seconds") { podcast.skip(-15) }
                        Button { podcast.cycleRate(); Haptics.press() } label: {
                            Text(rateText)
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundStyle(PodcastTheme.deep)
                                .frame(minWidth: 58, minHeight: 36)
                                .background(Capsule().fill(accent))
                        }
                        .accessibilityLabel("Speed \(rateText)")
                        pill("goforward.30", label: "Ahead 30 seconds") { podcast.skip(30) }
                        Spacer(minLength: 0)
                    }
                    if let summary = e.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 12))
                            .foregroundStyle(soft)
                            .lineLimit(6)
                    }
                }
                .padding(14)
            }
            // The cover's colours, as a song's cover colours Now Playing.
            .background {
                ZStack {
                    LinearGradient(colors: [PodcastTheme.mid, PodcastTheme.deep], startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let ink {
                        AlbumBackdrop(palette: ink)
                            .id(ink)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.9), value: ink)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "mic").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.rowSubtext)
                Text("Nothing playing").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.rowSubtext)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var rateText: String {
        let r = podcast.rate
        return (r == r.rounded() ? String(format: "%.0f", r) : String(format: "%g", r)) + "×"
    }

    private var progress: Double {
        podcast.duration > 0 ? min(1, podcast.elapsed / podcast.duration) : 0
    }

    /// Not the real audio: a steady pattern per episode, so the bar reads like a waveform.
    private var waveform: some View {
        let seed = Double(podcast.episode?.id ?? 1)
        return GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { i in
                    let x = Double(i)
                    let h = 0.25 + 0.75 * abs(sin(x * 1.7 + seed) * cos(x * 0.4 + seed / 7))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Double(i) / Double(barCount) < progress ? accent : Color.white.opacity(0.22))
                        .frame(height: geo.size.height * h)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                guard podcast.duration > 0, geo.size.width > 0 else { return }
                podcast.seek(to: podcast.duration * Double(max(0, min(1, v.location.x / geo.size.width))))
            })
        }
        .frame(height: 38)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(PodcastFormat.clock(podcast.elapsed))
        .accessibilityAdjustableAction { direction in
            podcast.skip(direction == .increment ? 30 : -15)
        }
    }

    private func pill(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 36)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .accessibilityLabel(label)
    }
}
