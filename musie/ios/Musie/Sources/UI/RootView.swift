import SwiftUI
import UIKit

/// The player body: screen on top, click wheel below, sized to fit any iPhone.
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: PlayerController

    /// The phone's appearance setting, which the dark body would otherwise override.
    private var systemScheme: ColorScheme {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            // Sized so the wheel sits balanced under the screen: equal space above and below it.
            let wheel = min(width * 0.62, geo.size.height * 0.31, 250)
            VStack(spacing: 0) {
                DeviceScreen(model: model, player: player)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                Spacer(minLength: 18)
                ClickWheel(
                    diameter: wheel,
                    isPlaying: player.state == .playing,
                    canGoBack: model.canGoBack,
                    onScroll: { model.scroll(by: $0) },
                    onMenu: { model.menu() },
                    onNext: { model.next() },
                    onPrevious: { model.previous() },
                    onScanBegin: { model.beginScan($0) },
                    onScanEnd: { model.endScan() },
                    onPlayPause: { model.playPause() },
                    onSelect: { model.select() },
                    canHoldSelect: model.centredPlaylist != nil,
                    onHoldSelect: { model.holdingDelete = $0 },
                    onHoldSelectDone: { model.deleteCentredPlaylist() },
                    tint: model.bodyPalette?.accent ?? .white
                )
                // The wheel is glass on the dark body whatever the phone's setting.
                .environment(\.colorScheme, .dark)
                .animation(.easeInOut(duration: 1.2), value: model.bodyPalette)
                // Keeps the wheel clear of the home bar on short phones.
                Spacer(minLength: 28)
            }
            .frame(width: width, height: geo.size.height)
        }
        // Measure to the phone's real bottom edge, not the top of the home bar, so the wheel sits
        // midway between the screen and the bottom instead of riding high.
        .ignoresSafeArea(.container, edges: .bottom)
        // The screen and wheel keep the phone's own light or dark look; only the body goes dark.
        .environment(\.colorScheme, systemScheme)
        .background(
            // Black until something plays, then the song's (or episode's) cover colours, fading from one to the next.
            ZStack {
                Color.black
                if let palette = model.bodyPalette {
                    AlbumBackdrop(palette: palette)
                        .id(palette)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 1.4), value: model.bodyPalette)
        )
        // Light status bar text over the dark body.
        .preferredColorScheme(.dark)
        .ignoresSafeArea(.keyboard)
    }
}
