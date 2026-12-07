import SwiftUI

@main
struct MusieApp: App {
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = Settings()
        Haptics.enabled = settings.haptics
        let base = (Bundle.main.object(forInfoDictionaryKey: "MusieAPIBaseURL") as? String).flatMap(URL.init(string:))
            ?? MusieShared.defaultBaseURL
        MusieShared.baseURL = base
        let api = HTTPMusieAPI(baseURL: base, tokens: KeychainTokenStore())
        // Made now, not when the first screen draws: a widget button can start Musie in the
        // background, and the model must be there to take the command.
        let model = AppModel(api: api, settings: settings, store: LocalStore(), suggester: YouTubeSuggest())
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, player: model.player)
                .task { await model.refreshAll() }
                .onOpenURL { url in
                    if let link = MusieLink(url: url) { model.handle(link) }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.refreshFriends() } }
                }
        }
    }
}
