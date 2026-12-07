import SwiftUI

@main
struct MusieApp: App {
    @StateObject private var model: AppModel

    init() {
        let settings = Settings()
        Haptics.enabled = settings.haptics
        let base = (Bundle.main.object(forInfoDictionaryKey: "MusieAPIBaseURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://qxicmbqqyedtggaowvrr.supabase.co/functions/v1/musie-api")!
        let api = HTTPMusieAPI(baseURL: base, tokens: KeychainTokenStore())
        _model = StateObject(wrappedValue: AppModel(api: api, settings: settings, store: LocalStore(), suggester: YouTubeSuggest()))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, player: model.player)
                .task { await model.refreshAll() }
        }
    }
}
