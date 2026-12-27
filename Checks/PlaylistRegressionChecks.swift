import Foundation
import VibeWaveCore

extension RegressionChecks {
    /// Реальные item providers, очередь и теги проверяются на копиях тестовых файлов.
    static func checkPlaylistInteractions(in support: URL, fixtures: URL) throws {
        let root = support.appendingPathComponent("PlaylistInteractions", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let tracks = try ["First", "Second", "Next"].map { name in
            let url = root.appendingPathComponent(name).appendingPathExtension("mp3")
            try manager.copyItem(at: fixtures.appendingPathComponent("silence.mp3"), to: url)
            return Track(url: url, duration: 0.26)
        }
        let first = tracks[0], second = tracks[1], next = tracks[2]
        var edit = AudioTagEdit()
        edit.fields = [.artist: "Тестовый исполнитель", .title: "Тестовый трек", .album: "Альбом"]
        _ = try AudioMetadataFile.write(edit, to: next.url)

        let suite = "VibeWave.PlaylistInteractions.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = PlayerModel(supportDirectory: root, playbackDefaults: defaults)
        let source = Playlist(name: "Source", tracks: [first, second])
        let target = Playlist(name: "Target", tracks: [next])
        model.playlists = [source, target]

        let payloads = source.tracks.map { TrackDragPayload(playlistID: source.id, trackID: $0.id) }
        precondition(DropReceiver.receive([trackProvider(payloads)], model: model, playlistID: target.id, before: next.id))
        waitFor { model.tracks(in: target.id)?.count == 3 }
        precondition(model.tracks(in: source.id)?.isEmpty == true)
        precondition(model.tracks(in: target.id)?.map(\.id) == tracks.map(\.id))
        model.removeTracks([TrackDragPayload(playlistID: target.id, trackID: first.id),
                            TrackDragPayload(playlistID: target.id, trackID: next.id)])
        precondition(model.tracks(in: target.id)?.map(\.id) == [second.id])

        model.repeatMode = .queue
        model.play(first, in: [first, second])
        model.previous()
        precondition(model.current?.id == second.id)
        model.stop()

        model.repeatMode = .off
        model.shuffleEnabled = true
        model.play(first, in: [first, second])
        model.playNext(next)
        precondition(model.nextTrack?.id == next.id)
        model.next()
        precondition(model.current?.id == next.id)
        model.toggle()
        waitFor { model.trackPresentation.currentMetadata.fields[.album] == "Альбом" }
        precondition(model.displayTitle(for: next) == "Тестовый исполнитель — Тестовый трек")
        model.previous()
        precondition(model.current?.id == first.id)
        model.stop()

        model.playNext(second)
        model.playNext(next)
        model.toggle()
        precondition(model.current?.id == next.id && model.nextTrack?.id == second.id)
        model.stop()
        print("PASS: multi-track drag and removal, previous wrap, Play Next during shuffle and before playback, current tags")
    }
}
