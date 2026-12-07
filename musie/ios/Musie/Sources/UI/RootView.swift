import SwiftUI

/// The player body: screen on top, click wheel below, sized to fit any iPhone.
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var player: PlayerController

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
                    onSelect: { model.select() }
                )
                Spacer(minLength: 12)
            }
            .frame(width: width, height: geo.size.height)
        }
        .background(
            LinearGradient(colors: Theme.bodyGradient(model.settings.theme), startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.35), value: model.settings.theme)
        )
        .ignoresSafeArea(.keyboard)
    }
}
