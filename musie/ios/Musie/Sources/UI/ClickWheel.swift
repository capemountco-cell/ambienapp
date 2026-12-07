import SwiftUI

/// The click wheel: drag around the ring to scroll, tap MENU / ⏭ / ⏮ / ⏯ on the ring, press the centre to select.
struct ClickWheel: View {
    let diameter: CGFloat
    let isPlaying: Bool
    /// False on the home screen, where MENU has nowhere to go: it answers with a soft tap instead.
    var canGoBack = true
    var onScroll: (Int) -> Void
    var onMenu: () -> Void
    var onNext: () -> Void
    var onPrevious: () -> Void
    /// ⏮ (-1) or ⏭ (+1) held down: rewind or fast-forward until released.
    var onScanBegin: (Int) -> Void = { _ in }
    var onScanEnd: () -> Void = {}
    var onPlayPause: () -> Void
    var onSelect: () -> Void
    /// True where holding the centre button does something (Playlists: delete the centre playlist).
    var canHoldSelect = false
    /// The centre button held: `true` once the hold starts (a ring fills), then `false` if let go
    /// early. `onHoldSelectDone` fires when the hold runs its course.
    var onHoldSelect: (Bool) -> Void = { _ in }
    var onHoldSelectDone: () -> Void = {}
    /// The song's accent colour, for the pressed labels and the scroll arc.
    var tint: Color = .white

    @State private var lastAngle: Double?
    @State private var accumulator = StepAccumulator(degreesPerStep: 18)
    @State private var travelled: Double = 0
    @State private var pressedZone: WheelZone?
    @State private var centerPressed = false
    /// Where the thumb is on the ring while scrolling, for the graphite arc that follows it.
    @State private var arcAngle: Double?
    @State private var holdTask: Task<Void, Never>?
    @State private var scanning = false
    @State private var holdingSelect = false
    /// The centre hold ran its course, so letting go isn't a press.
    @State private var holdSelectFired = false

    /// How long the centre button must be held, after the short wait that tells a hold from a press.
    static let holdSelectDuration: Double = 1.2

    /// Length of the scroll arc as a fraction of the circle (about 25°).
    private static let arcLength = 0.07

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
        // Clear glass tinted with the song's accent: the backdrop's colours pass straight through,
        // so the wheel belongs to every cover instead of sitting on it as a grey disc.
        Circle()
            .fill(RadialGradient(colors: [.white.opacity(0.08), .white.opacity(0.02)], center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: diameter * 0.6))
            .overlay(Circle().fill(tint.opacity(0.06)))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(zoneHighlight)
            .overlay(scrollArc)
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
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
                .stroke(tint.opacity(0.14), lineWidth: radius - centerDiameter / 2)
                .rotationEffect(.degrees(angle - 90 - 45))
                .padding((radius - centerDiameter / 2) / 2)
                .allowsHitTesting(false)
        }
    }

    private var scrollArc: some View {
        Circle()
            .trim(from: 0, to: Self.arcLength)
            .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            .frame(width: diameter * 0.8, height: diameter * 0.8)
            // Trim starts at 3 o'clock; WheelMath's 0° is 12 o'clock. Centre the arc on the thumb.
            .rotationEffect(.degrees((arcAngle ?? 0) - 90 - Self.arcLength * 180))
            .opacity(arcAngle == nil ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: arcAngle == nil)
            .allowsHitTesting(false)
    }

    private func labelColor(_ zone: WheelZone) -> Color {
        // Labels and icons: soft white on every cover (tinted ones got lost on dark, saturated art).
        pressedZone == zone ? .white : Color.white.opacity(0.8)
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
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(labelColor(.menu))
                .offset(y: -(radius - inset))
            Image(systemName: "forward.end.alt.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(labelColor(.next))
                .offset(x: radius - inset)
            Image(systemName: "backward.end.alt.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(labelColor(.previous))
                .offset(x: -(radius - inset))
            Image(systemName: "playpause.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(labelColor(.playPause))
                .offset(y: radius - inset)
        }
        .animation(.easeOut(duration: 0.09), value: pressedZone)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var centerButton: some View {
        Circle()
            .fill(.black.opacity(centerPressed ? 0.26 : 0.16))
            .overlay(Circle().fill(tint.opacity(0.05)))
            .overlay(Circle().fill(LinearGradient(colors: [.white.opacity(centerPressed ? 0.02 : 0.06), .clear], startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(
                // Inner shadow while held, so the button looks pushed in.
                Circle()
                    .stroke(Color.black.opacity(centerPressed ? 0.35 : 0), lineWidth: 5)
                    .blur(radius: 3)
                    .offset(y: 1.5)
                    .mask(Circle())
            )
            .shadow(color: .black.opacity(centerPressed ? 0.04 : 0.14), radius: 4, y: 2)
            .frame(width: centerDiameter, height: centerDiameter)
            .scaleEffect(centerPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.08), value: centerPressed)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !centerPressed {
                            centerPressed = true
                            Haptics.select()
                            // The centre button takes its own touches, so the hold starts here,
                            // not in the ring's gesture.
                            startCenterHold()
                        }
                        if hypot(value.translation.width, value.translation.height) >= centerDiameter / 2 { stopHold() }
                    }
                    .onEnded { value in
                        centerPressed = false
                        let wasHolding = holdingSelect || holdSelectFired
                        stopHold()
                        holdSelectFired = false
                        // A hold that started (or ran its course) isn't a press.
                        if wasHolding { return }
                        if hypot(value.translation.width, value.translation.height) < centerDiameter / 2 { onSelect() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Select")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSelect() }
    }

    /// A ring button's tap. It plays when the tap is confirmed rather than on touch-down, because
    /// every scroll also starts on one of the buttons; the graphite highlight shows at once instead.
    private func tapHaptic(for zone: WheelZone) {
        switch zone {
        case .menu:
            if canGoBack { Haptics.press() } else { Haptics.nothing() }
        case .next, .previous, .playPause: Haptics.press()
        case .center: Haptics.select()
        case .outside: break
        }
    }

    /// Holding ⏮ or ⏭ for half a second starts rewinding or fast-forwarding.
    private func startHold(for zone: WheelZone?) {
        holdTask?.cancel()
        holdSelectFired = false
        if zone == .center {
            startCenterHold()
            return
        }
        let direction: Int
        switch zone {
        case .next: direction = 1
        case .previous: direction = -1
        default: return
        }
        holdTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, lastAngle != nil, travelled <= 12 else { return }
            scanning = true
            Haptics.press()
            onScanBegin(direction)
        }
    }

    /// Holding the centre button: after a short wait a ring fills, and when it completes the hold fires.
    private func startCenterHold() {
        holdTask?.cancel()
        holdSelectFired = false
        guard canHoldSelect else { return }
        holdTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            holdingSelect = true
            Haptics.press()
            onHoldSelect(true)
            try? await Task.sleep(nanoseconds: UInt64(Self.holdSelectDuration * 1_000_000_000))
            guard !Task.isCancelled, holdingSelect else { return }
            holdingSelect = false
            holdSelectFired = true
            Haptics.press()
            onHoldSelectDone()
        }
    }

    private func stopHold() {
        holdTask?.cancel()
        holdTask = nil
        if holdingSelect {
            holdingSelect = false
            onHoldSelect(false)
        }
        if scanning {
            scanning = false
            onScanEnd()
        }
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
                    Haptics.prepare()
                    startHold(for: pressedZone)
                }
                let angle = WheelMath.angle(of: value.location, center: center)
                // Ignore the jitter right at the hub where angles are unstable.
                guard WheelMath.distance(value.location, center) > Double(centerDiameter) * 0.3, let last = lastAngle else { return }
                let delta = WheelMath.delta(from: last, to: angle)
                lastAngle = angle
                travelled += abs(delta)
                if travelled > 12 {
                    pressedZone = nil
                    arcAngle = angle
                    stopHold()
                }
                if scanning { return }
                let steps = accumulator.add(delta)
                if steps != 0 { onScroll(steps) }
            }
            .onEnded { value in
                let wasScanning = scanning
                let wasHolding = holdingSelect || holdSelectFired
                stopHold()
                holdSelectFired = false
                defer {
                    lastAngle = nil
                    pressedZone = nil
                    arcAngle = nil
                }
                // A held ⏮ / ⏭ already rewound or fast-forwarded; releasing it isn't a tap.
                if wasScanning || wasHolding { return }
                let moved = hypot(value.translation.width, value.translation.height)
                guard travelled < 12, moved < 14 else { return }
                let center = CGPoint(x: radius, y: radius)
                let zone = WheelMath.zone(of: value.startLocation, center: center, outerRadius: Double(radius), innerRadius: Double(centerDiameter / 2))
                tapHaptic(for: zone)
                switch zone {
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
