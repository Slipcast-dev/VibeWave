import CoreServices
import Foundation
import VibeWaveCore

/// FSEvents объединяет изменения в дереве папки. Сканирование выполняет обычный импорт,
/// поэтому удаление файлов, отмена и недоступные тома проходят через один путь.
final class FolderMonitor {
    private final class Callback {
        let changed: @MainActor () -> Void

        init(_ changed: @escaping @MainActor () -> Void) {
            self.changed = changed
        }
    }

    let sourceURL: URL
    let bookmark: Data?
    private let root: URL
    private let accessing: Bool
    private let stream: FSEventStreamRef

    init?(folder: MusicFolder, changed: @escaping @MainActor () -> Void) {
        var stale = false
        let root = folder.bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        } ?? folder.url
        let accessing = root.startAccessingSecurityScopedResource()
        let callback = Callback(changed)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { info in
                guard let info = info else { return nil }
                return UnsafeRawPointer(Unmanaged<Callback>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info = info { Unmanaged<Callback>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info = info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in callback.changed() }
        }, &context, [root.resolvingSymlinksInPath().path] as CFArray,
           FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, flags) else {
            if accessing { root.stopAccessingSecurityScopedResource() }
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            if accessing { root.stopAccessingSecurityScopedResource() }
            return nil
        }
        sourceURL = folder.url
        bookmark = folder.bookmark
        self.root = root
        self.accessing = accessing
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        if accessing { root.stopAccessingSecurityScopedResource() }
    }
}

extension PlayerModel {
    func updateFolderMonitors() {
        guard watchFolders else { return }
        let ids = Set(folders.map(\.id))
        folderMonitors = folderMonitors.filter { ids.contains($0.key) }
        pendingFolderScans.formIntersection(ids)
        for folder in folders {
            if let monitor = folderMonitors[folder.id],
               monitor.sourceURL == folder.url, monitor.bookmark == folder.bookmark { continue }
            let id = folder.id
            folderMonitors[id] = FolderMonitor(folder: folder) { [weak self] in
                guard let self = self, self.folders.contains(where: { $0.id == id }) else { return }
                self.pendingFolderScans.insert(id)
                self.scanNextChangedFolder()
            }
        }
    }

    func scanNextChangedFolder() {
        guard !importing, let folder = folders.first(where: { pendingFolderScans.contains($0.id) }) else { return }
        pendingFolderScans.remove(folder.id)
        rescanFolder(folder.id, automatically: true)
    }
}
