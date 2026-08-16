import Foundation
import Observation
import ShazamKit

/// Listens to the microphone and identifies songs using the Shazam catalog.
@MainActor
@Observable
final class SongDetector {
    enum State: Equatable {
        case idle
        case listening
    }

    private(set) var state: State = .idle

    /// The song currently being matched, if any.
    private(set) var currentMatch: SHMatchedMediaItem?

    /// All unique songs detected while listening, in order of detection.
    private(set) var detectedSongs: [SHMatchedMediaItem] = []

    private(set) var errorMessage: String?

    private let session = SHManagedSession()
    private var detectionTask: Task<Void, Never>?

    func startListening() {
        guard state == .idle else { return }
        errorMessage = nil
        state = .listening

        detectionTask = Task {
            await session.prepare()

            for await result in session.results {
                switch result {
                case let .match(match):
                    guard let item = match.mediaItems.first else { break }
                    print("[\(Date.now.formatted(date: .omitted, time: .standard))] Detected song: \(item.title ?? "Unknown Title") — \(item.artist ?? "Unknown Artist")")
                    currentMatch = item

                    if !detectedSongs.contains(where: { $0.shazamID == item.shazamID }) {
                        detectedSongs.append(item)
                    }
                case .noMatch:
                    currentMatch = nil
                case let .error(error, _):
                    if let shError = error as? SHError {
                        switch shError.code {
                        case .matchAttemptFailed:
                            errorMessage = """
                            Couldn't reach the Shazam catalog. Check your network, and verify \
                            that ShazamKit is enabled for this App ID in the developer portal.
                            """
                        case .signatureInvalid:
                            errorMessage = "Couldn't generate a signature — the audio may be silent."
                        case .signatureDurationInvalid:
                            errorMessage = "The captured audio was too short or too long to match."
                        default:
                            errorMessage = shError.localizedDescription
                        }
                    } else {
                        errorMessage = error.localizedDescription
                    }
                    stopListening()
                    return
                }
            }
        }
    }

    func stopListening() {
        detectionTask?.cancel()
        detectionTask = nil
        session.cancel()
        currentMatch = nil
        state = .idle
    }

    func clearDetectedSongs() {
        detectedSongs.removeAll()
    }
}
