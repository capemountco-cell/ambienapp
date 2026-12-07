import AVFoundation
import Foundation
import ShazamKit

/// A song Shazam recognised from the microphone.
struct IdentifiedSong: Codable, Hashable, Identifiable {
    var title: String
    var artist: String
    var artworkURL: URL?
    var appleMusicURL: URL?
    var identifiedAt: Date

    var id: String { "\(artist)|\(title)|\(identifiedAt.timeIntervalSince1970)" }
    /// What Musie searches for to play it.
    var query: String { "\(artist) \(title)" }
}

enum IdentifyError: LocalizedError, Equatable {
    case noMatch
    case microphoneDenied
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noMatch: return "Couldn't recognise that song"
        case .microphoneDenied: return "Musie needs the microphone to listen. Turn it on in Settings › Musie."
        case let .failed(message): return message
        }
    }
}

/// Listens through the microphone and names the song that's playing. A protocol so tests can fake it.
@MainActor
protocol SongIdentifying: AnyObject {
    func identify() async throws -> IdentifiedSong
    func cancel()
}

/// Apple's Shazam catalog via ShazamKit. Needs the ShazamKit App Service turned on for the app's
/// bundle id in the Apple Developer portal (Identifiers › App Services).
@MainActor
final class ShazamIdentifier: SongIdentifying {
    private var session: SHManagedSession?
    private var timedOut = false
    /// Give up after this long without a match.
    var timeout: Duration = .seconds(20)

    func identify() async throws -> IdentifiedSong {
        guard await AVAudioApplication.requestRecordPermission() else { throw IdentifyError.microphoneDenied }
        let session = SHManagedSession()
        self.session = session
        defer {
            session.cancel()
            self.session = nil
            // Back to plain playback so Musie's own music sounds right again.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        let limit = timeout
        timedOut = false
        let watchdog = Task { [weak self, weak session] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.timedOut = true
            session?.cancel()
        }
        defer { watchdog.cancel() }
        switch await session.result() {
        case let .match(match):
            guard let item = match.mediaItems.first else { throw IdentifyError.noMatch }
            return IdentifiedSong(
                title: item.title ?? "Unknown song",
                artist: item.artist ?? "Unknown artist",
                artworkURL: item.artworkURL,
                appleMusicURL: item.appleMusicURL,
                identifiedAt: Date()
            )
        case .noMatch:
            throw IdentifyError.noMatch
        case let .error(error, _):
            if Task.isCancelled { throw CancellationError() }
            if timedOut { throw IdentifyError.noMatch }
            let ns = error as NSError
            if ns.domain == SHErrorDomain, ns.code == SHError.Code.matchAttemptFailed.rawValue {
                throw IdentifyError.failed("Shazam isn't switched on for this build of Musie. It needs the ShazamKit service on the app's signing ID.")
            }
            throw IdentifyError.failed(error.localizedDescription)
        }
    }

    func cancel() {
        session?.cancel()
    }
}
