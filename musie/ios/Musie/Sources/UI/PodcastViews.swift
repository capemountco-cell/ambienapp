import SwiftUI

/// Podcasts gets a plum tint of its own, so it reads as its own corner of Musie.
enum PodcastTheme {
    static let deep = Color(red: 0.16, green: 0.10, blue: 0.21)
    static let mid = Color(red: 0.24, green: 0.15, blue: 0.31)
    static let accent = Color(red: 0.85, green: 0.72, blue: 0.94)
    static let soft = Color(red: 0.80, green: 0.75, blue: 0.85)
}

/// Apple's Top Shows as a little Cover Flow above the Podcasts menus. On Top Shows it follows the
/// highlighted row; elsewhere it shows the chart's #1.
struct PodcastShelf: View {
    let shows: [PodcastShow]
    let focus: Int

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [PodcastTheme.deep, PodcastTheme.mid], startPoint: .top, endPoint: .bottom)
            if shows.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(PodcastTheme.accent).controlSize(.small)
                    Text("Loading Top Shows…").font(.system(size: 12, weight: .medium)).foregroundStyle(PodcastTheme.soft)
                }
                .frame(maxHeight: .infinity)
            } else {
                covers
                    .padding(.bottom, 34)
                    .frame(maxHeight: .infinity)
                caption
                    .padding(.bottom, 8)
            }
        }
        .frame(height: 150)
        .clipped()
    }

    private var current: Int { min(max(0, focus), shows.count - 1) }

    private var covers: some View {
        ZStack {
            ForEach(Array(shows.enumerated()), id: \.element.id) { i, show in
                let offset = i - current
                if abs(offset) <= 3 {
                    AlbumCover(url: show.artwork, size: offset == 0 ? 86 : 62, corner: offset == 0 ? 8 : 6)
                        .shadow(color: .black.opacity(offset == 0 ? 0.5 : 0.25), radius: offset == 0 ? 10 : 4, y: 4)
                        .rotation3DEffect(.degrees(offset == 0 ? 0 : (offset < 0 ? 50 : -50)), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                        .offset(x: offset == 0 ? 0 : CGFloat(offset) * 38 + (offset < 0 ? -34 : 34))
                        .opacity(offset == 0 ? 1 : 0.8 - Double(abs(offset)) * 0.12)
                        .zIndex(Double(10 - abs(offset)))
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: current)
        .accessibilityHidden(true)
    }

    private var caption: some View {
        let show = shows[current]
        return VStack(spacing: 1) {
            Text("#\(current + 1) · \(show.name)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(show.genre.map { "\($0) · Apple Podcasts chart" } ?? "Top Shows · Apple Podcasts chart")
                .font(.system(size: 11))
                .foregroundStyle(PodcastTheme.soft)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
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
                                .foregroundStyle(PodcastTheme.accent)
                                .lineLimit(1)
                            Text(e.title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(3)
                            if let date = PodcastFormat.date(e.releaseDate) {
                                Text(date).font(.system(size: 11)).foregroundStyle(PodcastTheme.soft)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    waveform
                    HStack {
                        Text(PodcastFormat.clock(podcast.elapsed))
                        Spacer()
                        Text(podcast.isPlaying ? "Playing" : "Paused")
                        Spacer()
                        Text(podcast.duration > 0 ? "-" + PodcastFormat.clock(podcast.duration - podcast.elapsed) : "--:--")
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(PodcastTheme.soft)
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        pill("gobackward.15", label: "Back 15 seconds") { podcast.skip(-15) }
                        Button { podcast.cycleRate(); Haptics.press() } label: {
                            Text(rateText)
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundStyle(PodcastTheme.deep)
                                .frame(minWidth: 58, minHeight: 36)
                                .background(Capsule().fill(PodcastTheme.accent))
                        }
                        .accessibilityLabel("Speed \(rateText)")
                        pill("goforward.30", label: "Ahead 30 seconds") { podcast.skip(30) }
                        Spacer(minLength: 0)
                    }
                    if let summary = e.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 12))
                            .foregroundStyle(PodcastTheme.soft)
                            .lineLimit(6)
                    }
                }
                .padding(14)
            }
            .background(LinearGradient(colors: [PodcastTheme.mid, PodcastTheme.deep], startPoint: .topLeading, endPoint: .bottomTrailing))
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
                        .fill(Double(i) / Double(barCount) < progress ? PodcastTheme.accent : Color.white.opacity(0.22))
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
