import SwiftUI

/// The click wheel: drag around the ring to scroll, tap MENU / ⏭ / ⏮ / ⏯ on the ring, press the centre to select.
struct ClickWheel: View {
    let diameter: CGFloat
    let isPlaying: Bool
    var onScroll: (Int) -> Void
    var onMenu: () -> Void
    var onNext: () -> Void
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onSelect: () -> Void

    @State private var lastAngle: Double?
    @State private var accumulator = StepAccumulator(degreesPerStep: 18)
    @State private var travelled: Double = 0
    @State private var pressedZone: WheelZone?
    @State private var centerPressed = false

    private var radius: CGFloat { diameter / 2 }
    private var centerDiameter: CGFloat { diameter * 0.38 }

    var body: some View {
        ZStack {
            ring
            labels
            centerButton
        }
        .frame(width: diameter, height: diameter)
    }

    private var ring: some View {
        Circle()
            .fill(LinearGradient(colors: [Theme.wheelTop, Theme.wheelBottom], startPoint: .top, endPoint: .bottom))
            .overlay(Circle().stroke(Theme.wheelEdge, lineWidth: 1))
            .overlay(zoneHighlight)
            .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            .contentShape(Circle())
            .gesture(dragGesture)
            .accessibilityElement()
            .accessibilityLabel("Click wheel")
            .accessibilityHint("Swipe up or down to scroll")
            .accessibilityAdjustableAction { direction in
                onScroll(direction == .increment ? 1 : -1)
            }
            .accessibilityAction(named: "Menu", onMenu)
            .accessibilityAction(named: "Next", onNext)
            .accessibilityAction(named: "Previous", onPrevious)
            .accessibilityAction(named: isPlaying ? "Pause" : "Play", onPlayPause)
    }

    @ViewBuilder
    private var zoneHighlight: some View {
        if let zone = pressedZone, let angle = Self.angle(for: zone) {
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(Color.black.opacity(0.06), lineWidth: radius - centerDiameter / 2)
                .rotationEffect(.degrees(angle - 90 - 45))
                .padding((radius - centerDiameter / 2) / 2)
                .allowsHitTesting(false)
        }
    }

    private static func angle(for zone: WheelZone) -> Double? {
        switch zone {
        case .menu: return 0
        case .next: return 90
        case .playPause: return 180
        case .previous: return 270
        default: return nil
        }
    }

    private var labels: some View {
        let inset = (radius - centerDiameter / 2) / 2
        return ZStack {
            Text("MENU")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .tracking(1.5)
                .offset(y: -(radius - inset))
            Image(systemName: "forward.end.alt.fill")
                .font(.system(size: 17, weight: .bold))
                .offset(x: radius - inset)
            Image(systemName: "backward.end.alt.fill")
                .font(.system(size: 17, weight: .bold))
                .offset(x: -(radius - inset))
            Image(systemName: "playpause.fill")
                .font(.system(size: 17, weight: .bold))
                .offset(y: radius - inset)
        }
        .foregroundStyle(Theme.wheelLabel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var centerButton: some View {
        Circle()
            .fill(LinearGradient(colors: centerPressed ? [Theme.centerBottom, Theme.centerTop] : [Theme.centerTop, Theme.centerBottom], startPoint: .top, endPoint: .bottom))
            .overlay(Circle().stroke(Theme.wheelEdge, lineWidth: 1))
            .shadow(color: .black.opacity(centerPressed ? 0.02 : 0.10), radius: 2, y: 1)
            .frame(width: centerDiameter, height: centerDiameter)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in centerPressed = true }
                    .onEnded { value in
                        centerPressed = false
                        if hypot(value.translation.width, value.translation.height) < centerDiameter / 2 { onSelect() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Select")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSelect() }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let center = CGPoint(x: radius, y: radius)
                if lastAngle == nil {
                    // A new touch: remember where it started so a short touch counts as a button press.
                    travelled = 0
                    accumulator.reset()
                    lastAngle = WheelMath.angle(of: value.startLocation, center: center)
                    pressedZone = WheelMath.zone(of: value.startLocation, center: center, outerRadius: Double(radius), innerRadius: Double(centerDiameter / 2))
                }
                let angle = WheelMath.angle(of: value.location, center: center)
                // Ignore the jitter right at the hub where angles are unstable.
                guard WheelMath.distance(value.location, center) > Double(centerDiameter) * 0.3, let last = lastAngle else { return }
                let delta = WheelMath.delta(from: last, to: angle)
                lastAngle = angle
                travelled += abs(delta)
                if travelled > 12 { pressedZone = nil }
                let steps = accumulator.add(delta)
                if steps != 0 { onScroll(steps) }
            }
            .onEnded { value in
                defer {
                    lastAngle = nil
                    pressedZone = nil
                }
                let moved = hypot(value.translation.width, value.translation.height)
                guard travelled < 12, moved < 14 else { return }
                let center = CGPoint(x: radius, y: radius)
                switch WheelMath.zone(of: value.startLocation, center: center, outerRadius: Double(radius), innerRadius: Double(centerDiameter / 2)) {
                case .menu: onMenu()
                case .next: onNext()
                case .previous: onPrevious()
                case .playPause: onPlayPause()
                case .center: onSelect()
                case .outside: break
                }
            }
    }
}
