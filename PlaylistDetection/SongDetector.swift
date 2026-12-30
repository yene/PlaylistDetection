//
//  SongDetector.swift
//  PlaylistDetection
//

import Accelerate
import AudioToolbox
import AVFAudio
import Foundation
import Observation
import ShazamKit

/// Listens to an audio input and identifies songs using the Shazam catalog.
@MainActor
@Observable
final class SongDetector {
    enum State: Equatable {
        case idle
        case listening
    }

    enum DetectionError: LocalizedError {
        case microphoneAccessDenied
        case inputUnavailable

        var errorDescription: String? {
            switch self {
            case .microphoneAccessDenied: "Microphone access was denied."
            case .inputUnavailable: "The selected audio input is unavailable."
            }
        }
    }

    private(set) var state: State = .idle

    /// The song currently being matched, if any.
    private(set) var currentMatch: SHMatchedMediaItem?

    /// All unique songs detected while listening, in order of detection.
    private(set) var detectedSongs: [SHMatchedMediaItem] = []

    private(set) var errorMessage: String?

    /// The loudness of the incoming audio (0...1) while a capture window is running.
    private(set) var inputLevel: Float = 0

    /// Whether audio is being recorded right now; capture windows alternate
    /// with pauses between match attempts.
    private(set) var isCapturing = false

    /// The audio input devices currently available for recording.
    private(set) var availableInputs: [AudioInputDevice] = []

    /// The input to record from; `nil` uses the system default input.
    var selectedInput: AudioInputDevice?

    /// Stops listening when a previously detected song plays again,
    /// which indicates the playlist has looped back to the start.
    var stopWhenSongRepeats = false

    /// Automatically restarts listening when an error occurs.
    var keepRetryingOnError = true

    private let session = SHSession()
    private let audioEngine = AVAudioEngine()
    private var detectionTask: Task<Void, Never>?

    /// The audio recorded per match attempt; the Shazam catalog accepts 3–12 second query signatures.
    private let attemptDuration: Duration = .seconds(6)

    /// The pause after a successful detection before the next match attempt.
    private let matchCooldown: Duration = .seconds(30)

    init() {
        refreshAvailableInputs()
    }

    func refreshAvailableInputs() {
        availableInputs = AudioInputDevice.allInputs()
        if let selectedInput, !availableInputs.contains(selectedInput) {
            self.selectedInput = nil
        }
    }

    func startListening() {
        guard state == .idle else { return }
        errorMessage = nil
        state = .listening

        detectionTask = Task {
            guard await AVAudioApplication.requestRecordPermission() else {
                errorMessage = DetectionError.microphoneAccessDenied.errorDescription
                stopListening()
                return
            }

            while !Task.isCancelled {
                do {
                    let signature = try await recordSignature()
                    let result = await session.result(from: signature)

                    switch result {
                    case let .match(match):
                        guard let item = match.mediaItems.first else { break }
                        print("""
                        [\(Date.now.formatted(date: .omitted, time: .standard))] Detected song: \(item.title ?? "Unknown Title") — \(item.artist ?? "Unknown Artist")
                          subtitle: \(item.subtitle ?? "-")
                          album: \(item.albumName ?? "-")
                          genres: \(item.genres.isEmpty ? "-" : item.genres.joined(separator: ", "))
                          isrc: \(item.isrc ?? "-")
                          shazamID: \(item.shazamID ?? "-")
                          appleMusicID: \(item.appleMusicID ?? "-")
                          appleMusicURL: \(item.appleMusicURL?.absoluteString ?? "-")
                          webURL: \(item.webURL?.absoluteString ?? "-")
                          artworkURL: \(item.artworkURL?.absoluteString ?? "-")
                          videoURL: \(item.videoURL?.absoluteString ?? "-")
                          explicitContent: \(item.explicitContent)
                          creationDate: \(item.creationDate?.formatted() ?? "-")
                          matchOffset: \(item.matchOffset)
                          predictedCurrentMatchOffset: \(item.predictedCurrentMatchOffset)
                          frequencySkew: \(item.frequencySkew)
                        """)
                        currentMatch = item

                        if detectedSongs.contains(where: { $0.shazamID == item.shazamID }) {
                            if stopWhenSongRepeats, detectedSongs.last?.shazamID != item.shazamID {
                                print("Detected song already added, we may reached the end of the playlist and want to stop")
                                stopListening()
                                return
                            }
                        } else {
                            detectedSongs.append(item)
                        }

                        // Pause before the next match attempt; exits early if cancelled.
                        try await Task.sleep(for: matchCooldown)
                    case .noMatch:
                        currentMatch = nil
                    case let .error(error, _):
                        if let shError = error as? SHError {
                            print("Detection error \(shError.code) \(shError.localizedDescription)")
                            // Detection error SHErrorCode(rawValue: 201) The operation couldn’t be completed. (com.apple.ShazamKit error 201.)

                            // TODO: handle the error properly, 202 should be shazam catalog not added to idnetifier
                            switch shError.code {
                            // invalidAudioFormat 100
                            // audioDiscontinuity 101
                            case .signatureInvalid: // 200
                                errorMessage = "Couldn't generate a signature — the audio may be silent."

                            case .signatureDurationInvalid: // 201
                                // NOTE: this happens when no audio is detected for more than x seconds.
                                errorMessage = "The captured audio was too short or too long to match."

                            case .matchAttemptFailed: // 202
                                errorMessage = """
                                Couldn't reach the Shazam catalog. Check your network, and verify \
                                that ShazamKit is enabled for this App ID in the developer portal.
                                """
                            // customCatalogInvalid 300
                            // customCatalogInvalidURL 301
                            // mediaLibrarySyncFailed 400
                            // internalError 500

                            default:
                                errorMessage = shError.localizedDescription
                            }
                        } else {
                            print("Unkown Error \(error.localizedDescription)")
                            // Unkown Error The operation couldn’t be completed. (com.apple.ShazamCore error 102.)
                            errorMessage = error.localizedDescription
                        }
                        if keepRetryingOnError {
                            errorMessage = error.localizedDescription + " Restarting listening..."
                            stopListening()
                            startListening()
                        } else {
                            errorMessage = error.localizedDescription
                            stopListening()
                        }
                        return
                    }
                } catch is CancellationError {
                    break
                } catch {
                    errorMessage = error.localizedDescription
                    stopListening()
                    return
                }
            }
        }
    }

    func stopListening() {
        detectionTask?.cancel()
        detectionTask = nil
        audioEngine.stop()
        currentMatch = nil
        isCapturing = false
        inputLevel = 0
        state = .idle
    }

    func clearDetectedSongs() {
        detectedSongs.removeAll()
    }

    /// Records one window of audio from the selected input and converts it into a query signature.
    private func recordSignature() async throws -> SHSignature {
        let inputNode = audioEngine.inputNode
        if let selectedInput {
            try setInputDevice(selectedInput.id, on: inputNode)
        }

        let inputFormat = inputNode.inputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, let collector = SignatureCollector(inputFormat: inputFormat) else {
            throw DetectionError.inputUnavailable
        }

        inputNode.installTap(onBus: 0, bufferSize: 8192, format: inputFormat) { [weak self] buffer, _ in
            collector.append(buffer)
            let level = Self.normalizedLevel(of: buffer)
            Task { @MainActor in
                self?.inputLevel = level
            }
        }
        defer {
            inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            isCapturing = false
            inputLevel = 0
        }

        audioEngine.prepare()
        try audioEngine.start()
        isCapturing = true
        try await Task.sleep(for: attemptDuration)
        return collector.signature()
    }

    /// Points the engine's input unit at a specific Core Audio device.
    private func setInputDevice(_ deviceID: AudioDeviceID, on node: AVAudioInputNode) throws {
        guard let audioUnit = node.audioUnit else {
            throw DetectionError.inputUnavailable
        }

        var deviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw DetectionError.inputUnavailable
        }
    }

    /// Maps a buffer's RMS loudness onto 0...1, treating -60 dB and below as silence.
    private nonisolated static func normalizedLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = UnsafeBufferPointer(start: channelData[0], count: Int(buffer.frameLength))
        let rms = vDSP.rootMeanSquare(samples)
        guard rms > 0 else { return 0 }

        let decibels = 20 * log10(rms)
        let silenceFloor: Float = -60
        return min(max((decibels - silenceFloor) / -silenceFloor, 0), 1)
    }
}

extension SHMediaItem {
    /// ShazamKit has no public album property; catalog matches carry the album
    /// under this undocumented key, so it may be missing.
    var albumName: String? {
        self[SHMediaItemProperty("sh_albumName")] as? String
    }
}

/// Converts tapped audio buffers to a ShazamKit-compatible format and accumulates them
/// into a signature generator. Marked `@unchecked Sendable` because access is serialized
/// by construction: the audio tap is the only writer, and `signature()` is only called
/// after the tap is removed.
private final class SignatureCollector: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let generator = SHSignatureGenerator()

    init?(inputFormat: AVAudioFormat) {
        guard let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            return nil
        }
        self.outputFormat = outputFormat
        self.converter = converter
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        var provided = false
        var conversionError: NSError?
        converter.convert(to: converted, error: &conversionError) { _, status in
            if provided {
                status.pointee = .noDataNow
                return nil
            }
            provided = true
            status.pointee = .haveData
            return buffer
        }

        guard conversionError == nil, converted.frameLength > 0 else { return }
        try? generator.append(converted, at: nil)
    }

    func signature() -> SHSignature {
        generator.signature()
    }
}
