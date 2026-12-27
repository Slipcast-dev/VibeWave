import AppKit
import Foundation
import VibeWaveCore

extension RegressionChecks {
    /// Использует те же providers, что Finder. FSEvents получает изменение от отдельного процесса.
    static func checkMixedImportAndFolderMonitoring(in support: URL, fixtures: URL) throws {
        let manager = FileManager.default
        let root = support.appendingPathComponent("MixedImport", isDirectory: true)
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let source = fixtures.appendingPathComponent("silence.mp3")
        let trackInFolder = nested.appendingPathComponent("Inside.mp3")
        let outside = root.appendingPathComponent("Outside.mp3")
        try manager.copyItem(at: source, to: trackInFolder)
        try manager.copyItem(at: source, to: outside)

        let model = PlayerModel(supportDirectory: root, watchFolders: true)
        let existing = Track(url: source, duration: 0.26)
        let playlist = Playlist(name: "Target", tracks: [existing])
        model.playlists = [playlist]
        let providers = [folder, outside].map { NSItemProvider(object: $0 as NSURL) }
        precondition(DropReceiver.receive(providers, model: model, playlistID: playlist.id, before: existing.id))
        waitFor { !model.importing && !model.folders.isEmpty }
        precondition(model.tracks(in: playlist.id)?.map(\.url) == [outside, source])
        precondition(model.folders.first?.tracks.map { $0.url.resolvingSymlinksInPath().path } ==
                     [trackInFolder.resolvingSymlinksInPath().path],
                     "Содержимое папки: \(model.folders.first?.tracks.map { $0.url.path } ?? [])")

        let watchCopy = nested.appendingPathComponent("Watched.mp3")
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/cp")
        copy.arguments = [source.path, watchCopy.path]
        try copy.run()
        copy.waitUntilExit()
        precondition(copy.terminationStatus == 0)
        let watchedPath = watchCopy.resolvingSymlinksInPath().path
        waitFor {
            model.folders.first?.tracks.contains { $0.url.resolvingSymlinksInPath().path == watchedPath } == true
                && !model.importing
        }

        let otherFolder = root.appendingPathComponent("Second", isDirectory: true)
        try manager.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        let manifest = root.appendingPathComponent("Songs.m3u")
        try "Outside.mp3\n".write(to: manifest, atomically: true, encoding: .utf8)
        let initialFolders = model.folders
        let initialPlaylists = model.playlists
        model.receiveFiles([otherFolder, manifest, outside])
        model.cancelImport()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        precondition(model.folders == initialFolders && model.playlists == initialPlaylists && model.openTracks.isEmpty)

        model.receiveFiles([otherFolder, manifest, outside])
        waitFor { !model.importing }
        precondition(model.folders.count == 2 && model.playlists.count == 2 && model.openTracks.map(\.url) == [outside])
        print("PASS: mixed Finder import, insertion, cancellation, playlist files and recursive FSEvents")
    }
}
