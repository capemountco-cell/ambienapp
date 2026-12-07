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
