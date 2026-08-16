import ShazamKit
import SwiftUI

struct ContentView: View {
    @State private var detector = SongDetector()

    var body: some View {
        VStack(spacing: 16) {
            currentMatchSection

            inputPicker

            Toggle("Stop detection when song plays twice", isOn: $detector.stopWhenSongRepeats)
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)

            listenButton

            if let errorMessage = detector.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            Divider()

            detectedSongsSection
        }
        .padding()
        .frame(minWidth: 400, minHeight: 500)
    }

    @ViewBuilder
    private var currentMatchSection: some View {
        if let match = detector.currentMatch {
            HStack(spacing: 12) {
                artwork(for: match, size: 64)

                VStack(alignment: .leading) {
                    Text(match.title ?? "Unknown Title")
                        .font(.headline)
                    Text(match.artist ?? "Unknown Artist")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding()
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        } else {
            HStack(spacing: 8) {
                Image(systemName: detector.state == .listening ? "waveform" : "waveform.slash")
                    .imageScale(.large)
                    .symbolEffect(.variableColor, isActive: detector.state == .listening)
                Text(detector.state == .listening ? "Listening…" : "Not listening")
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private var inputPicker: some View {
        HStack {
            Picker("Audio Input", selection: $detector.selectedInput) {
                Text("System Default").tag(nil as AudioInputDevice?)
                ForEach(detector.availableInputs) { input in
                    Text(input.name).tag(Optional(input))
                }
            }

            Button {
                detector.refreshAvailableInputs()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh available inputs")
        }
        .disabled(detector.state == .listening)
    }

    private var listenButton: some View {
        Button {
            if detector.state == .listening {
                detector.stopListening()
            } else {
                detector.startListening()
            }
        } label: {
            Label(
                detector.state == .listening ? "Stop Listening" : "Start Listening",
                systemImage: detector.state == .listening ? "stop.circle.fill" : "shazam.logo.fill"
            )
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
    }

    private var detectedSongsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Detected Songs")
                    .font(.title3.bold())
                Spacer()
                if !detector.detectedSongs.isEmpty {
                    Button("Clear") {
                        detector.clearDetectedSongs()
                    }
                }
            }

            if detector.detectedSongs.isEmpty {
                Text("Songs you detect will appear here.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                List(detector.detectedSongs) { song in
                    HStack(spacing: 12) {
                        artwork(for: song, size: 40)

                        VStack(alignment: .leading) {
                            Text(song.title ?? "Unknown Title")
                                .font(.body)
                            Text(song.artist ?? "Unknown Artist")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if let url = song.appleMusicURL {
                            Link(destination: url) {
                                Image(systemName: "arrow.up.right.square")
                            }
                            .help("Open in Apple Music")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func artwork(for item: SHMediaItem, size: CGFloat) -> some View {
        AsyncImage(url: item.artworkURL) { image in
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
        } placeholder: {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

#Preview {
    ContentView()
}
