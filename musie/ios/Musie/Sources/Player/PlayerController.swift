import AVFoundation
import Foundation
import SwiftUI
import WebKit

enum PlaybackState: Equatable {
    case idle, loading, playing, paused, buffering, ended
}

/// Drives YouTube's official IFrame player inside a WKWebView. The full player shows on Now
/// Playing and a small one in the title bar elsewhere. Playback carries on when the app goes to
/// the background or the phone locks. Musie never extracts streams.
/// Auto-play-next loads the next video into the same embedded player when the current one ends.
@MainActor
final class PlayerController: NSObject, ObservableObject {
    @Published private(set) var queue = PlayQueue()
    @Published private(set) var state: PlaybackState = .idle
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isRefilling = false
    @Published var notice: String?
    /// Apple's catalog entry for the current song (cover, clean title, artist, album), once found.
    @Published private(set) var album: AlbumInfo?
    /// Colours from the current song's cover, which tint the whole app. Nil: plain black.
    @Published private(set) var palette: AlbumPalette?
    /// Plays the current song again when it ends, until it's switched off or another song starts.
    @Published private(set) var repeatOne = false
    private let albums = AlbumLookup()

    let webView: WKWebView
    private let api: MusieAPI
    private let settings: Settings
    private var playerReady = false
    private var pendingLoad: (id: String, autoplay: Bool)?
    private var prefetchTask: Task<Void, Never>?
    /// Called whenever the queue changes, so the app can persist it.
    var onQueueChange: ((PlayQueue) -> Void)?
    /// Called when the queue runs out; returns true if it started something else to play.
    var onQueueEnd: (() -> Bool)?

    var current: Pick? { queue.current }
    var upNext: Pick? { queue.upNext(threshold: settings.autoplay ? settings.threshold : 0) }

    init(api: MusieAPI, settings: Settings) {
        self.api = api
        self.settings = settings
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        // The page (and YouTube's frame inside it) always believes it's visible, so the player
        // doesn't pause itself when the app goes to the background or the screen locks.
        config.userContentController.addUserScript(WKUserScript(source: YouTubeEmbed.keepVisibleScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        super.init()
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        // Musie draws its own controls over the video: YouTube's overlay never takes a tap, and the
        // page can't be navigated away (a tap on YouTube's title or logo used to try to open
        // youtube.com and bring the app down).
        webView.isUserInteractionEnabled = false
        webView.uiDelegate = self
        config.userContentController.add(WeakMessageHandler(self), name: "musie")
        webView.loadHTMLString(YouTubeEmbed.html(origin: YouTubeEmbed.origin), baseURL: URL(string: YouTubeEmbed.origin))
        startBackgroundAudio()
    }

    // MARK: Background playback

    private var wasPlayingWhenBackgrounded = false
    private var backgroundedAt: Date?

    private func startBackgroundAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willEnterForeground() }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            let resume = ((note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0) & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            MainActor.assumeIsolated { if ended && resume { self?.resumeIfNeeded(force: true) } }
        }
        // Headphones unplugged, a Bluetooth speaker dropping out, or iOS restarting its audio:
        // take the session back so sound comes out of whatever's connected now.
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.mediaServicesWereResetNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reclaimAudio() }
            }
        }
    }

    /// True while Identify Song has the microphone: leave the audio session alone until it's done.
    var microphoneInUse = false

    /// Back to plain playback with sound, e.g. after Shazam borrowed the microphone.
    func reclaimAudio() {
        guard !microphoneInUse else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try? session.setCategory(.playback, mode: .default) }
        try? session.setActive(true)
        js("typeof loud === 'function' && player && loud()")
    }

    private func didEnterBackground() {
        wasPlayingWhenBackgrounded = state == .playing || state == .buffering || state == .loading
        guard wasPlayingWhenBackgrounded else { return }
        backgroundedAt = Date()
        try? AVAudioSession.sharedInstance().setActive(true)
        // iOS may pause web video as the app leaves the screen. The page undoes that at once;
        // these are a fallback in case it couldn't.
        for delay in [0.1, 0.5, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.resumeIfNeeded(force: false) }
        }
    }

    private func willEnterForeground() {
        if wasPlayingWhenBackgrounded { resumeIfNeeded(force: false) }
        wasPlayingWhenBackgrounded = false
        backgroundedAt = nil
    }

    private func resumeIfNeeded(force: Bool) {
        guard current != nil, force || wasPlayingWhenBackgrounded else { return }
        guard state != .playing else { return }
        js("player && player.playVideo && player.playVideo()")
    }

    // MARK: Queue control

    /// Plays `picks` starting at `index`. Mood results use relevance order for what follows.
    func play(_ picks: [Pick], startAt index: Int, mode: QueueMode, query: String?, playlist: String? = nil) {
        var q = PlayQueue()
        q.load(picks, startAt: index, mode: mode, query: query, playlist: playlist)
        queue = q
        startCurrent(autoplay: true)
    }

    /// Adds songs to the end of the queue. If the queue had already run out, the first new one starts.
    func append(_ picks: [Pick]) {
        guard !picks.isEmpty, current != nil else { return }
        var q = queue
        let added = q.append(picks)
        queue = q
        onQueueChange?(q)
        if added > 0, state == .ended { advance(userInitiated: false) }
    }

    /// Brings back the queue saved at the last launch, cued but not playing.
    func restore(_ saved: PlayQueue) {
        guard saved.current != nil else { return }
        queue = saved
        state = .paused
        load(videoId: saved.current!.id, autoplay: false)
        loadArtwork(for: saved.current!)
    }

    func togglePlayPause() {
        guard current != nil else { return }
        switch state {
        case .playing, .buffering, .loading:
            js("player && player.pauseVideo && player.pauseVideo()")
            state = .paused
        default:
            if state == .ended { js("player && player.seekTo && player.seekTo(0, true)") }
            js("player && player.playVideo && player.playVideo()")
            state = .loading
        }
    }

    func next() {
        advance(userInitiated: true)
    }

    /// Turns "repeat this song" on or off. Returns the new setting.
    @discardableResult
    func toggleRepeatOne() -> Bool {
        guard current != nil else { return false }
        repeatOne.toggle()
        return repeatOne
    }

    func previous() {
        // Like any player: a few seconds in, "previous" restarts the song.
        if currentTime > 4 {
            seek(to: 0)
            return
        }
        var q = queue
        if q.goBack() {
            queue = q
            startCurrent(autoplay: true, logPlay: false)
        } else {
            seek(to: 0)
        }
    }

    // MARK: Seeking

    private var scrubber = Scrubber()
    private var commitTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?

    /// The wheel on Now Playing: moves the time on screen at once, seeks once the wheel stops.
    func scrub(steps: Int) {
        guard current != nil, duration > 0 else { return }
        currentTime = scrubber.step(steps, current: currentTime, duration: duration)
        scheduleCommit(after: 0.3)
    }

    /// Held ⏮ (-1) or ⏭ (+1): rewinds or fast-forwards, faster the longer it's held, like an iPod.
    func beginScan(_ direction: Int) {
        guard current != nil, duration > 0, direction != 0 else { return }
        scanTask?.cancel()
        commitTask?.cancel()
        scanTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                let speed: Double = ticks < 8 ? 2 : ticks < 20 ? 4 : 8
                self.currentTime = self.scrubber.move(by: Double(direction) * speed, current: self.currentTime, duration: self.duration)
                if ticks % 2 == 0 { Haptics.tick() }
                ticks += 1
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    func endScan() {
        scanTask?.cancel()
        scanTask = nil
        commitSeek()
    }

    func seek(by seconds: Double) {
        guard current != nil, duration > 0 else { return }
        currentTime = scrubber.move(by: seconds, current: currentTime, duration: duration)
        commitSeek()
    }

    func seek(to seconds: Double) {
        commitTask?.cancel()
        scrubber.reset()
        currentTime = seconds
        _ = scrubber.move(by: 0, current: seconds, duration: max(duration, seconds + 1))
        commitSeek()
    }

    private func scheduleCommit(after delay: Double) {
        commitTask?.cancel()
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.commitSeek()
        }
    }

    private func commitSeek() {
        commitTask?.cancel()
        commitTask = nil
        guard let t = scrubber.commit() else { return }
        currentTime = t
        js("player && player.seekTo && player.seekTo(\(t), true)")
    }

    func stop() {
        js("player && player.stopVideo && player.stopVideo()")
        prefetchTask?.cancel()
        queue.clear()
        state = .idle
        currentTime = 0
        duration = 0
        palette = nil
        onQueueChange?(queue)
    }

    // MARK: Auto-play

    private func advance(userInitiated: Bool) {
        let threshold = settings.autoplay || userInitiated ? settings.threshold : 0
        switch queue.nextDecision(threshold: threshold) {
        case let .play(i):
            var q = queue
            q.start(at: i)
            queue = q
            startCurrent(autoplay: true)
        case .refill:
            Task { await refillThenAdvance() }
        case .end:
            if onQueueEnd?() == true { return }
            state = .ended
            notice = "That's the end of the queue."
        }
    }

    private func refillThenAdvance() async {
        guard let query = queue.query, !isRefilling else { return }
        isRefilling = true
        notice = "Finding more songs for “\(query)”…"
        defer { isRefilling = false }
        do {
            let more = try await api.search(query: query, exclude: queue.allIds, round: queue.round + 1)
            var q = queue
            q.append(more.picks)
            queue = q
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
        // Play the best of what we have now, even if below the threshold.
        switch queue.nextDecision(threshold: settings.threshold, allowRefill: false) {
        case let .play(i):
            var q = queue
            q.start(at: i)
            queue = q
            startCurrent(autoplay: true)
        default:
            state = .ended
        }
    }

    /// Fetches the next round in the background when the good picks are almost used up, so the
    /// next song starts instantly when this one ends.
    private func prefetchIfNeeded() {
        guard settings.autoplay, queue.shouldPrefetch(threshold: settings.threshold), let query = queue.query, prefetchTask == nil else { return }
        let exclude = queue.allIds
        let round = queue.round + 1
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            defer { self.prefetchTask = nil }
            guard let more = try? await self.api.search(query: query, exclude: exclude, round: round), !Task.isCancelled else { return }
            guard self.queue.query == query else { return }
            var q = self.queue
            q.append(more.picks)
            self.queue = q
            self.onQueueChange?(q)
        }
    }

    private func startCurrent(autoplay: Bool, logPlay: Bool = true) {
        guard let pick = current else { return }
        repeatOne = false
        scanTask?.cancel()
        commitTask?.cancel()
        scrubber.reset()
        currentTime = 0
        duration = Double(pick.track.durationSeconds ?? 0)
        state = .loading
        notice = nil
        album = nil
        loadArtwork(for: pick)
        load(videoId: pick.id, autoplay: autoplay)
        onQueueChange?(queue)
        if logPlay {
            let api = self.api
            let query = queue.query
            Task { try? await api.logPlay(pick, query: query) }
        }
        prefetchIfNeeded()
    }

    /// Apple's catalog entry and the cover's colours for `pick`. The video's thumbnail tints the
    /// app at once; Apple's cover, when found, refines it.
    private func loadArtwork(for pick: Pick) {
        let albums = self.albums
        Task { [weak self] in
            await self?.loadPalette(from: pick.track.thumbnailUrl.flatMap(URL.init(string:)), for: pick)
            let info = await albums.info(for: pick.track)
            guard let self, self.current?.id == pick.id else { return }
            self.album = info
            if let art = info?.artworkURL { await self.loadPalette(from: art, for: pick) }
        }
    }

    private func loadPalette(from url: URL?, for pick: Pick) async {
        guard let url, let found = await PaletteLookup.shared.palette(for: url), current?.id == pick.id else { return }
        palette = found
    }

    // MARK: JavaScript bridge

    private func load(videoId: String, autoplay: Bool) {
        guard playerReady else {
            pendingLoad = (videoId, autoplay)
            return
        }
        js("loadMusie('\(videoId)', \(autoplay))")
    }

    private func js(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    fileprivate func handle(_ body: [String: Any]) {
        switch body["event"] as? String {
        case "ready":
            playerReady = true
            if let pending = pendingLoad {
                pendingLoad = nil
                load(videoId: pending.id, autoplay: pending.autoplay)
            }
        case "state":
            switch body["value"] as? Int {
            case 0:
                if repeatOne {
                    // Same song again from the top.
                    currentTime = 0
                    js("player && player.seekTo && player.seekTo(0, true); player && player.playVideo && player.playVideo()")
                    state = .loading
                } else {
                    state = .ended
                    advance(userInitiated: false)
                }
            case 1: state = .playing
            case 2:
                // A pause in the first seconds after leaving the screen is iOS's, not the user's.
                if wasPlayingWhenBackgrounded, let at = backgroundedAt, Date().timeIntervalSince(at) < 4 {
                    js("player && player.playVideo && player.playVideo()")
                } else {
                    state = .paused
                }
            case 3: state = .buffering
            case 5: if state != .loading { state = .paused }
            default: break
            }
        case "time":
            let t = (body["current"] as? Double) ?? 0
            let d = (body["duration"] as? Double) ?? 0
            if scrubber.accept(reported: t), abs(t - currentTime) > 0.25 { currentTime = t }
            if d > 0, abs(d - duration) > 0.5 { duration = d }
        case "error":
            // 2 bad id, 5 HTML5 error, 100 removed, 101/150 embedding disabled by the owner: skip it.
            let code = body["code"] as? Int ?? -1
            notice = code == 101 || code == 150 ? "That video can't play outside YouTube. Skipping." : "That video wouldn't play. Skipping."
            advance(userInitiated: false)
        default:
            break
        }
    }
}

/// WKUserContentController retains its handlers; this keeps the controller from leaking.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: PlayerController?

    init(_ target: PlayerController) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated {
            target?.handle(body)
        }
    }
}

enum YouTubeEmbed {
    /// Runs in every frame before its own scripts: reports the page as always visible and swallows
    /// the events that would make the player pause in the background.
    static let keepVisibleScript = """
    (function(){try{
      var d=document;
      Object.defineProperty(d,'hidden',{get:function(){return false},configurable:true});
      Object.defineProperty(d,'webkitHidden',{get:function(){return false},configurable:true});
      Object.defineProperty(d,'visibilityState',{get:function(){return 'visible'},configurable:true});
      Object.defineProperty(d,'webkitVisibilityState',{get:function(){return 'visible'},configurable:true});
      // iOS pauses the video itself as the app leaves the screen. Pauses YouTube asks for go
      // through pause(); a pause that didn't, around the moment the page really went hidden, is
      // the system's, and is undone at once so the music doesn't drop out.
      var realHidden=function(){try{return Object.getOwnPropertyDescriptor(Document.prototype,'hidden').get.call(d);}catch(e){return false;}};
      var hiddenAt=0, stray=null;
      var resume=function(el){try{var p=el.play();if(p&&p.catch){p.catch(function(){setTimeout(function(){try{el.play().catch(function(){});}catch(e){}},250);});}}catch(e){}};
      var wentHidden=function(){hiddenAt=Date.now();if(stray&&hiddenAt-stray.t<1500){var s=stray;stray=null;resume(s.el);}};
      var P=HTMLMediaElement.prototype, op=P.pause;
      P.pause=function(){this.__musiePause=Date.now();return op.apply(this,arguments);};
      d.addEventListener('pause',function(e){
        var el=e.target;
        if(!(el instanceof HTMLMediaElement)||el.ended)return;
        if(el.__musiePause&&Date.now()-el.__musiePause<1000)return;
        if(Date.now()-hiddenAt<4000||realHidden()){resume(el);}else{stray={el:el,t:Date.now()};}
      },true);
      ['visibilitychange','webkitvisibilitychange'].forEach(function(t){d.addEventListener(t,function(e){if(realHidden())wentHidden();e.stopImmediatePropagation();},true);});
      window.addEventListener('pagehide',function(e){wentHidden();e.stopImmediatePropagation();},true);
      window.addEventListener('blur',function(e){e.stopImmediatePropagation();},true);
    }catch(e){}})();
    """

    /// The page's origin. YouTube's embedded player needs a real https origin and referrer, so the
    /// page is loaded with this as its base URL and the same value is passed as the `origin` player var.
    static var origin: String {
        "https://" + (Bundle.main.bundleIdentifier ?? "app.musie.player").lowercased()
    }

    static func html(origin: String) -> String {
        """
        <!DOCTYPE html>
        <html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>html,body{margin:0;padding:0;background:#000;height:100%;width:100%;overflow:hidden}#player{position:absolute;inset:0;width:100%;height:100%}</style>
        </head><body>
        <div id="player"></div>
        <script>
        var player = null, ready = false;
        function post(m){ try { window.webkit.messageHandlers.musie.postMessage(m); } catch(e) {} }
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('player', {
            width: '100%', height: '100%',
            playerVars: { playsinline: 1, controls: 0, disablekb: 1, iv_load_policy: 3, rel: 0, modestbranding: 1, fs: 0, origin: '\(origin)', widget_referrer: '\(origin)' },
            events: {
              onReady: function(){ ready = true; post({event:'ready'}); },
              onStateChange: function(e){ if (e.data === 1) loud(); post({event:'state', value:e.data}); },
              onError: function(e){ post({event:'error', code:e.data}); }
            }
          });
        }
        // When WebKit won't let a video start with sound, YouTube quietly starts it muted: the clock
        // runs but nothing is heard. Musie is a music player, so it always plays with sound.
        function loud(){
          try {
            if (player.isMuted && player.isMuted()) player.unMute();
            if (player.getVolume && player.getVolume() < 100) player.setVolume(100);
          } catch(e) {}
        }
        function loadMusie(id, autoplay){
          if (!ready) return;
          if (autoplay) { player.loadVideoById(id); loud(); } else { player.cueVideoById(id); }
        }
        setInterval(function(){
          if (ready && player.getPlayerState && player.getPlayerState() === 1) loud();
          if (ready && player.getCurrentTime) {
            post({event:'time', current: player.getCurrentTime() || 0, duration: player.getDuration() || 0});
          }
        }, 500);
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
    }
}

extension PlayerController: WKUIDelegate {
    /// Links that ask for a new window ("Watch on YouTube") open nowhere.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }
}
