import AVFoundation
import Combine
import Foundation
import MediaPlayer

/// Plays podcast episodes (plain audio files) next to the YouTube song player. Only one of the
/// two plays at a time: AppModel pauses the other when one starts.
@MainActor
final class PodcastPlayer: ObservableObject {
    @Published private(set) var episode: PodcastEpisode?
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Float
    /// The episode cover's colours, which tint Podcast Now Playing and the whole app like a song's cover.
    @Published private(set) var palette: AlbumPalette?
    /// Set by AppModel: called when an episode starts, so the song player can pause.
    var onStart: (() -> Void)?

    static let rates: [Float] = [1, 1.25, 1.5, 2, 0.75]

    let library: PodcastLibrary
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastSaved = Date.distantPast

    init(library: PodcastLibrary) {
        self.library = library
        self.rate = library.rate
        self.episode = library.lastEpisode
        if let e = episode {
            elapsed = library.position(of: e.id)
            duration = e.duration ?? 0
        }
        loadPalette()
    }

    private var paletteTask: Task<Void, Never>?

    private func loadPalette() {
        paletteTask?.cancel()
        guard let e = episode, let url = e.artwork else { palette = nil; return }
        paletteTask = Task { [weak self] in
            let found = await PaletteLookup.shared.palette(for: url)
            guard !Task.isCancelled, let self, self.episode?.id == e.id else { return }
            self.palette = found
        }
    }

    /// Starts (or carries on with) an episode, from where you left off.
    func play(_ episode: PodcastEpisode) {
        if self.episode?.id == episode.id, player != nil {
            resume()
            return
        }
        save()
        teardown()
        guard let url = URL(string: episode.audioURL) else { return }
        self.episode = episode
        library.lastEpisode = episode
        loadPalette()
        duration = episode.duration ?? 0
        var start = library.isFinished(episode.id) ? 0 : library.position(of: episode.id)
        if duration > 0, start > duration - 10 { start = 0 }
        library.setFinished(false, episode.id)
        elapsed = start

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.player = player
        if start > 0 { player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
        resume()
    }

    func resume() {
        guard let episode else { return }
        if player == nil {
            play(episode)
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        onStart?()
        player?.playImmediately(atRate: rate)
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        save()
        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    /// Jumps by a number of seconds: -15 back, +30 ahead.
    func skip(_ seconds: Double) {
        seek(to: elapsed + seconds)
    }

    /// The wheel on the episode screen: each click is ten seconds.
    func scrub(steps: Int) {
        skip(Double(steps) * 10)
    }

    func seek(to seconds: Double) {
        let upper = duration > 0 ? duration - 1 : seconds
        let target = min(max(0, seconds), max(0, upper))
        elapsed = target
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        if let episode { library.setPosition(target, of: episode.id) }
        updateNowPlayingInfo()
    }

    /// 1× → 1.25× → 1.5× → 2× → 0.75× → 1×.
    func cycleRate() {
        let i = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(i + 1) % Self.rates.count]
        library.rate = rate
        if isPlaying { player?.rate = rate }
        updateNowPlayingInfo()
    }

    private func tick(_ time: CMTime) {
        guard time.seconds.isFinite else { return }
        elapsed = time.seconds
        if let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if Date().timeIntervalSince(lastSaved) > 5 { save() }
    }

    private func finished() {
        if let episode {
            library.setFinished(true, episode.id)
            library.setPosition(0, of: episode.id)
        }
        isPlaying = false
        elapsed = 0
        updateNowPlayingInfo()
    }

    private func save() {
        guard let episode, elapsed > 0 else { return }
        library.setPosition(elapsed, of: episode.id)
        lastSaved = Date()
    }

    private func teardown() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
    }

    private func updateNowPlayingInfo() {
        guard let episode else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode.title,
            MPMediaItemPropertyArtist: episode.showName,
            MPMediaItemPropertyMediaType: MPMediaType.podcast.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
