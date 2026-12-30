//
//  SongDetector.swift
//  PlaylistDetection
//

import Accelerate
import AudioToolbox
import AVFAudio
import CoreAudio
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
        case systemAudioUnavailable(OSStatus)

        var errorDescription: String? {
            switch self {
            case .microphoneAccessDenied: "Microphone access was denied."
            case .inputUnavailable: "The selected audio input is unavailable."
            case let .systemAudioUnavailable(status): "Couldn't capture system audio (error \(status))."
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

    /// The audio source to record from.
    var selectedInput: AudioInputSelection = .systemAudio

    /// Stops listening when a previously detected song plays again,
    /// which indicates the playlist has looped back to the start.
    var stopWhenSongRepeats = false

    /// Automatically restarts listening when an error occurs.
    var keepRetryingOnError = true

    private let session = SHSession()
    private let audioEngine = AVAudioEngine()
    private let systemAudioQueue = DispatchQueue(label: "dev.yannick.PlaylistDetection.systemAudio")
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
        if case let .device(device) = selectedInput, !availableInputs.contains(device) {
            selectedInput = .systemAudio
        }
    }

    func startListening() {
        guard state == .idle else { return }
        errorMessage = nil
        state = .listening

        detectionTask = Task {
            if selectedInput != .systemAudio {
                guard await AVAudioApplication.requestRecordPermission() else {
                    errorMessage = DetectionError.microphoneAccessDenied.errorDescription
                    stopListening()
                    return
                }
            }

            while !Task.isCancelled {
                do {
                    let signature = try await recordCurrentSourceSignature()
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
                                print("Detected song already added, we may have reached the end of the playlist and want to stop")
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

                            // TODO: handle the error properly, 202 should be shazam catalog not added to identifier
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
                            print("Unknown Error \(error.localizedDescription)")
                            // Unknown Error The operation couldn’t be completed. (com.apple.ShazamCore error 102.)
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

    /// Records one window of audio from the currently selected source.
    private func recordCurrentSourceSignature() async throws -> SHSignature {
        switch selectedInput {
        case .systemAudio:
            try await recordSystemAudioSignature()
        case .systemDefault:
            try await recordSignature(device: nil)
        case let .device(device):
            try await recordSignature(device: device)
        }
    }

    /// Records one window of audio from a microphone/input device and converts it into a query signature.
    private func recordSignature(device: AudioInputDevice?) async throws -> SHSignature {
        let inputNode = audioEngine.inputNode
        if let device {
            try setInputDevice(device.id, on: inputNode)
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

    /// Records one window of global system audio using a Core Audio process tap.
    private func recordSystemAudioSignature() async throws -> SHSignature {
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDescription.name = "PlaylistDetection System Audio Tap"
        tapDescription.muteBehavior = .unmuted
        tapDescription.isPrivate = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let createTapStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        guard createTapStatus == noErr else {
            throw DetectionError.systemAudioUnavailable(createTapStatus)
        }

        var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        var ioProcID: AudioDeviceIOProcID?
        defer {
            if let ioProcID, aggregateDeviceID != kAudioObjectUnknown {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            }
            if aggregateDeviceID != kAudioObjectUnknown {
                AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            }
            AudioHardwareDestroyProcessTap(tapID)
            isCapturing = false
            inputLevel = 0
        }

        var tapFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, &tapFormat)
        guard formatStatus == noErr,
              let inputFormat = AVAudioFormat(streamDescription: &tapFormat),
              let collector = SignatureCollector(inputFormat: inputFormat)
        else {
            throw DetectionError.systemAudioUnavailable(formatStatus == noErr ? -1 : formatStatus)
        }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "PlaylistDetection Tap Aggregate",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapDescription.uuid.uuidString],
            ],
        ]

        let createAggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &aggregateDeviceID
        )
        guard createAggregateStatus == noErr else {
            throw DetectionError.systemAudioUnavailable(createAggregateStatus)
        }

        let ioProcStatus = AudioDeviceCreateIOProcIDWithBlock(
            &ioProcID,
            aggregateDeviceID,
            systemAudioQueue
        ) { [weak self] _, inInputData, _, _, _ in
            guard let buffer = Self.pcmBuffer(copying: inInputData, format: inputFormat) else { return }
            collector.append(buffer)
            let level = Self.normalizedLevel(of: buffer)
            Task { @MainActor in
                self?.inputLevel = level
            }
        }
        guard ioProcStatus == noErr, let ioProcID else {
            throw DetectionError.systemAudioUnavailable(ioProcStatus)
        }

        let startStatus = AudioDeviceStart(aggregateDeviceID, ioProcID)
        guard startStatus == noErr else {
            throw DetectionError.systemAudioUnavailable(startStatus)
        }

        isCapturing = true
        try await Task.sleep(for: attemptDuration)
        return collector.signature()
    }

    /// Copies a Core Audio buffer list into a standalone `AVAudioPCMBuffer`.
    private nonisolated static func pcmBuffer(
        copying bufferListPointer: UnsafePointer<AudioBufferList>,
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPointer))
        guard let firstBuffer = inputBuffers.first else { return nil }

        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }
        let frameCount = AVAudioFrameCount(Int(firstBuffer.mDataByteSize) / bytesPerFrame)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else {
            return nil
        }

        buffer.frameLength = frameCount
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for index in 0 ..< min(inputBuffers.count, destinationBuffers.count) {
            guard let source = inputBuffers[index].mData,
                  let destination = destinationBuffers[index].mData
            else {
                continue
            }
            let byteCount = min(Int(inputBuffers[index].mDataByteSize), Int(destinationBuffers[index].mDataByteSize))
            memcpy(destination, source, byteCount)
        }
        return buffer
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
