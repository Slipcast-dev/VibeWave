import AppKit
import Combine
import VibeWaveCore

extension Notification.Name {
    static let focusTrackSearch = Self("local.vibewave.focus-track-search")
    static let revealPlayingTrack = Self("local.vibewave.reveal-playing-track")
    static let dismissPlayerSheet = Self("local.vibewave.dismiss-player-sheet")
}

/// Загружает только метаданные видимых строк и отдельно — обложку текущего трека.
@MainActor
final class TrackPresentation: ObservableObject {
    @Published private(set) var currentMetadata = AudioMetadata()
    @Published private(set) var artwork: NSImage?
    @Published private(set) var revision = 0
    private var current: Track?
    private var currentTask: Task<Void, Never>?
    private var fields: [URL: [AudioTagField: String]] = [:]
    private let reader = PresentationMetadataReader()

    func title(for track: Track) -> String {
        let tags = fields[track.url.standardizedFileURL] ?? [:]
        let title = tags[.title].flatMap { $0.isEmpty ? nil : $0 } ?? track.title
        guard let artist = tags[.artist], !artist.isEmpty else { return title }
        return "\(artist) — \(title)"
    }

    func loadTitle(for track: Track) async -> String {
        let url = track.url.standardizedFileURL
        guard fields[url] == nil else { return title(for: track) }
        let generation = revision
        let result = await reader.read(track, includeArtwork: false)
        guard !Task.isCancelled, generation == revision else { return title(for: track) }
        // Кэш ограничен: открытие большой библиотеки не закрепляет строки в памяти навсегда.
        if fields.count >= 4096 {
            let playingURL = current?.url.standardizedFileURL
            fields = fields.filter { $0.key == playingURL }
        }
        fields[url] = result.metadata.fields
        return title(for: track)
    }

    func setCurrent(_ track: Track?, reload: Bool = false) {
        guard reload || track != current else { return }
        currentTask?.cancel()
        current = track
        currentMetadata = AudioMetadata()
        artwork = nil
        guard let track else { return }

        currentTask = Task {
            let result = await reader.read(track, includeArtwork: true)
            guard !Task.isCancelled else { return }
            fields[track.url.standardizedFileURL] = result.metadata.fields
            artwork = result.image.map { NSImage(cgImage: $0, size: .zero) }
            currentMetadata = result.metadata
        }
    }

    func invalidate(_ urls: [URL]) {
        let paths = Set(urls.map(\.standardizedFileURL))
        for path in paths { fields.removeValue(forKey: path) }
        revision += 1
        if let current, paths.contains(current.url.standardizedFileURL) {
            setCurrent(current, reload: true)
        }
    }
}

/// Один исполнитель ограничивает число одновременных чтений при быстрой прокрутке.
private actor PresentationMetadataReader {
    func read(_ track: Track, includeArtwork: Bool) -> (metadata: AudioMetadata, image: CGImage?) {
        guard !Task.isCancelled, AudioFormat(url: track.url)?.readsTags == true,
              var metadata = try? TrackTagAccess.withURL(track, {
                  try AudioMetadataFile.read($0, includeArtwork: includeArtwork)
              }) else { return (AudioMetadata(), nil) }
        let image = metadata.artwork.flatMap { TrackTagAccess.thumbnail($0.data) }
        metadata.artwork = nil
        // Для подписей нужны только эти поля; длинные комментарии не попадают в кэш интерфейса.
        let fields: Set<AudioTagField> = includeArtwork ? [.title, .artist, .album] : [.title, .artist]
        metadata.fields = metadata.fields.filter { fields.contains($0.key) && !$0.value.isEmpty }
            .mapValues { String($0.prefix(1024)) }
        return (metadata, image)
    }
}

extension PlayerModel {
    func displayTitle(for track: Track) -> String { trackPresentation.title(for: track) }
}
