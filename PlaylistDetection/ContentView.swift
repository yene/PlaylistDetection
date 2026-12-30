import AppKit
import ShazamKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var detector = SongDetector()
    @State private var isExportingCSV = false

    var body: some View {
        VStack(spacing: 16) {
            currentMatchSection

            inputPicker

            inputLevelMeter

            Toggle("Stop detection when song plays twice", isOn: $detector.stopWhenSongRepeats)
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("Keep retrying on error", isOn: $detector.keepRetryingOnError)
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

    /// A live input level bar, dimmed between capture windows.
    private var inputLevelMeter: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform")
                .foregroundStyle(.secondary)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    Capsule()
                        .fill(.green)
                        .frame(width: proxy.size.width * CGFloat(detector.inputLevel))
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.15), value: detector.inputLevel)
        }
        .opacity(detector.isCapturing ? 1 : 0.4)
        .help(detector.isCapturing ? "Input level" : "Waiting for the next match attempt")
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
    }

    private var detectedSongsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Detected Songs")
                    .font(.title3.bold())
                Spacer()
                if !detector.detectedSongs.isEmpty {
                    Button("Export CSV") {
                        isExportingCSV = true
                    }
                    Button("Clear") {
                        detector.clearDetectedSongs()
                    }
                }
            }
            .fileExporter(
                isPresented: $isExportingCSV,
                document: CSVDocument(text: csv(for: detector.detectedSongs)),
                contentType: .commaSeparatedText,
                defaultFilename: "Detected Songs"
            ) { result in
                if case let .failure(error) = result {
                    print("CSV export failed: \(error.localizedDescription)")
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

                        if let songTitle = song.title, let songArtist = song.artist {
                            Button("Copy") {
                                let pasteboard = NSPasteboard.general
                                pasteboard.clearContents()
                                pasteboard.setString("\(songTitle) - \(songArtist)", forType: .string)
                            }
                        }

                        if let url = song.appleMusicURL {
                            Link(destination: url) {
                                Image(systemName: "music.note")
                            }
                            .help("Open in Apple Music")
                        }
                        if let url = song.webURL {
                            Link(destination: url) {
                                Image(systemName: "arrow.up.right.square")
                            }
                            .help("Open in web")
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

    private func csv(for songs: [SHMatchedMediaItem]) -> String {
        var rows = ["Title,Artist,Album,ShazamID,ISRC"]
        for song in songs {
            let fields = [song.title ?? "", song.artist ?? "", song.albumName ?? "", song.shazamID ?? "", song.isrc ?? ""]
            rows.append(fields.map(csvEscaped).joined(separator: ","))
        }
        return rows.joined(separator: "\n")
    }

    /// Wraps a field in quotes when it contains a comma, quote, or newline, per RFC 4180.
    private func csvEscaped(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else {
            return field
        }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// A plain-text CSV file for `fileExporter`.
private struct CSVDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

#Preview {
    ContentView()
}
