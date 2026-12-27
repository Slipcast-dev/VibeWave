import Foundation
import VibeWaveCore

/// Плейлисты, папки и перестановка треков. Все изменения сохраняются сразу,
/// кроме временной очереди вне плейлистов.
extension PlayerModel {
    func createPlaylist(_ name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let playlist = Playlist(name: value)
        playlists.append(playlist)
        selectedID = playlist.id
        save()
    }

    func renamePlaylist(_ id: UUID, name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = value
        save()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        if let current = current, playbackTracks?.contains(where: { $0.id == current.id }) != true { stop() }
        else { refreshPlaybackQueue() }
        save()
    }

    func removeFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        if let current = current, playbackTracks?.contains(where: { $0.id == current.id }) != true { stop() }
        else { refreshPlaybackQueue() }
        save()
    }

    /// Явный источник нужен для постоянного списка очереди при просмотре плейлиста.
    func removeTrack(_ id: UUID, from sourceID: UUID?) {
        removeTracks([TrackDragPayload(playlistID: sourceID, trackID: id)])
    }

    /// Удаляем строки из их источников, обновляя очередь и хранилище один раз.
    func removeTracks(_ payloads: [TrackDragPayload]) {
        let bySource = Dictionary(grouping: payloads, by: \.playlistID)
        guard !bySource.isEmpty else { return }
        var needsSave = false
        for (sourceID, entries) in bySource {
            guard let tracks = tracks(in: sourceID) else { continue }
            let ids = Set(entries.map(\.trackID))
            let kept = tracks.filter { !ids.contains($0.id) }
            guard kept.count != tracks.count else { continue }
            replaceTracks(kept, in: sourceID)
            needsSave = needsSave || sourceID != nil
        }
        if let current, payloads.contains(where: { $0.trackID == current.id }),
           playbackTracks?.contains(where: { $0.id == current.id }) != true {
            stop()
        } else {
            refreshPlaybackQueue()
        }
        if needsSave { save() }
    }

    /// Перестановка в общем списке «Вся музыка» без группировки.
    func moveInLibrary(_ id: UUID, before destination: UUID?) {
        moveInLibrary([id], before: destination)
    }

    func moveInLibrary(_ ids: [UUID], before destination: UUID?) {
        let original = libraryEntries.map(\.id)
        let available = Set(original)
        var moved = Set<UUID>()
        let moving = ids.filter { available.contains($0) && moved.insert($0).inserted }
        guard !moving.isEmpty, destination.map({ available.contains($0) && !moved.contains($0) }) ?? true else { return }
        var order = original.filter { !moved.contains($0) }
        let index = destination.flatMap { order.firstIndex(of: $0) } ?? order.endIndex
        order.insert(contentsOf: moving, at: index)
        guard order != original else { return }
        libraryOrder = order
        refreshPlaybackQueue()
        save()
    }

    func moveInLibraryBy(_ id: UUID, offset: Int) {
        let ids = libraryEntries.map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset), offset != 0 else { return }
        let target = index + offset
        moveInLibrary(id, before: offset < 0 ? ids[target] : (target + 1 < ids.count ? ids[target + 1] : nil))
    }

    func moveTrackBy(_ id: UUID, in sourceID: UUID?, offset: Int) {
        guard let tracks = tracks(in: sourceID), let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard tracks.indices.contains(target), target != index else { return }
        let destination = offset < 0 ? tracks[target].id : (target + 1 < tracks.count ? tracks[target + 1].id : nil)
        moveTrack(TrackDragPayload(playlistID: sourceID, trackID: id), to: sourceID, before: destination)
    }

    func moveTrack(_ payload: TrackDragPayload, to targetID: UUID?, before destination: UUID?) {
        moveTracks([payload], to: targetID, before: destination)
    }

    /// Внутри раздела меняется порядок. Между плейлистами записи переносятся,
    /// из очереди и папок — копируются. Изменения сохраняются после всего пакета.
    func moveTracks(_ payloads: [TrackDragPayload], to targetID: UUID?, before destination: UUID?) {
        guard var target = tracks(in: targetID),
              destination == nil || target.contains(where: { $0.id == destination }),
              !payloads.contains(where: { $0.playlistID == targetID && $0.trackID == destination }) else { return }
        let bySource = Dictionary(grouping: payloads, by: \.playlistID)
        var sources: [UUID?: [UUID: Track]] = [:]
        for (sourceID, _) in bySource {
            if let source = tracks(in: sourceID) {
                sources[sourceID] = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
        }
        var targetURLs = Set(target.map { $0.url.standardizedFileURL })
        var reordering = Set<UUID>()
        var removals: [UUID?: Set<UUID>] = [:]
        var insertions: [Track] = []
        var shouldPersist = targetID != nil
        let targetIsPlaylist = isPlaylist(targetID)
        let targetIsFolder = isFolder(targetID)
        for payload in payloads {
            let sourceID = payload.playlistID
            guard let track = sources[sourceID]?[payload.trackID] else { continue }
            if sourceID == targetID {
                guard reordering.insert(track.id).inserted else { continue }
            } else {
                guard !targetIsFolder, targetURLs.insert(track.url.standardizedFileURL).inserted else { continue }
                if targetIsPlaylist && isPlaylist(sourceID) { removals[sourceID, default: []].insert(track.id) }
            }
            shouldPersist = shouldPersist || sourceID != nil
            insertions.append(track)
        }
        guard !insertions.isEmpty else { return }

        for (sourceID, ids) in removals {
            if let source = tracks(in: sourceID) {
                replaceTracks(source.filter { !ids.contains($0.id) }, in: sourceID)
            }
            if playbackSource == .container(sourceID), let current, ids.contains(current.id) {
                playbackSource = .container(targetID)
            }
        }
        target.removeAll { reordering.contains($0.id) }
        let index = destination.flatMap { id in target.firstIndex { $0.id == id } } ?? target.endIndex
        target.insert(contentsOf: insertions, at: index)
        replaceTracks(target, in: targetID)
        refreshPlaybackQueue()
        if shouldPersist { save() }
    }
}
