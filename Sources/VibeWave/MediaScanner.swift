import AVFoundation
import Foundation
import os
import VibeWaveCore

/// Состояние фоновой задачи импорта для интерфейса. Хранит вид операции, а не текст:
/// подпись строится на текущем языке и меняется вместе с ним.
struct ImportProgress: Equatable {
    enum Kind: Equatable {
        case files
        case folder(String)
        case folders(Int)
    }

    var kind: Kind
    var done = 0
    /// nil — число файлов ещё неизвестно (идёт поиск в папке).
    var total: Int?

    func label(_ strings: Strings) -> String {
        let title: String
        switch kind {
        case .files: title = strings.progressFiles
        case .folder(let name): title = strings.progressFolder(name)
        case .folders(let count): title = strings.progressFolders(count)
        }
        guard let total = total else { return strings.progressSearching(title) }
        return strings.progressCount(title, done, total)
    }
}

/// Фоновая задача импорта или сканирования. Отмена и частота отчётов
/// защищены блокировкой: к задаче обращаются потоки сканирования и главный поток.
final class ImportJob: Sendable {
    private struct State {
        var cancelled = false
        var lastReport = Date.distantPast
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func cancel() { state.withLock { $0.cancelled = true } }

    /// Не чаще 10 раз в секунду, чтобы не перегружать SwiftUI; последний отчёт проходит всегда.
    func shouldReport(final: Bool) -> Bool {
        state.withLock { state in
            let now = Date()
            guard final || now.timeIntervalSince(state.lastReport) >= 0.1 else { return false }
            state.lastReport = now
            return true
        }
    }
}

/// Чтение аудиофайлов вне главного потока. Ничего не знает о модели и интерфейсе.
enum MediaScanner {
    /// (готово, всего); всего == nil, пока список файлов не известен.
    typealias Progress = @Sendable (Int, Int?) -> Void

    struct Batch: Sendable {
        var tracks: [Track] = []
        var failures: [String] = []
    }

    struct FolderScan: Sendable {
        /// Все подходящие файлы папки, включая уже известные.
        var files: [URL]
        /// Треки только для новых файлов.
        var added: Batch
        /// Закладка папки устарела (папку переименовали или перенесли): новый адрес и закладка.
        var relocated: (url: URL, bookmark: Data)? = nil
    }

    /// Открывает файлы параллельно; порядок результата совпадает с порядком urls.
    static func readTracks(_ urls: [URL], strings: Strings, job: ImportJob, progress: Progress) throws -> Batch {
        guard !urls.isEmpty else { return Batch() }
        var results = [Result<Track, Error>?](repeating: nil, count: urls.count)
        let counter = Counter()
        progress(0, urls.count)
        results.withUnsafeMutableBufferPointer { buffer in
            // Ограничиваем число одновременных потоков, чтобы не исчерпать лимит файловых дескрипторов.
            let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount, urls.count))
            let nextIndex = Counter()
            let slots = buffer
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while !job.isCancelled {
                    let index = nextIndex.increment() - 1
                    guard index < urls.count else { break }
                    slots[index] = probe(urls[index])
                    progress(counter.increment(), urls.count)
                }
            }
        }
        if job.isCancelled { throw CancellationError() }
        var batch = Batch()
        for (url, result) in zip(urls, results) {
            switch result {
            case .success(let track)?: batch.tracks.append(track)
            case .failure(let error)?: batch.failures.append("\(url.lastPathComponent): \(AudioDecoding.message(error, strings: strings))")
            case nil: break
            }
        }
        return batch
    }

    /// nil — папка недоступна. known — стандартизованные URL уже известных треков:
    /// их не открываем повторно, поэтому обновление большой папки почти мгновенно.
    static func scanFolder(_ folder: URL, bookmark: Data?, known: Set<URL> = [], strings: Strings, job: ImportJob,
                           progress: Progress) throws -> FolderScan? {
        var root = folder
        var stale = false
        if let data = bookmark,
           let resolved = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                                   bookmarkDataIsStale: &stale) {
            root = resolved
        }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        progress(0, nil)
        guard let files = try MusicFiles.collect(in: root, isCancelled: { job.isCancelled }) else { return nil }
        let fresh = files.filter { !known.contains($0.standardizedFileURL) }
        var scan = FolderScan(files: files, added: try readTracks(fresh, strings: strings, job: job, progress: progress))
        if stale, let renewed = try? root.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                                       relativeTo: nil) {
            scan.relocated = (root, renewed)
        }
        return scan
    }

    /// Проверка файла тем же декодером (AudioPCMSource), что и при воспроизведении.
    private static func probe(_ url: URL) -> Result<Track, Error> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let duration: TimeInterval = try {
                let audio = try AudioDecoding.open(url)
                let rate = audio.processingFormat.sampleRate
                return rate > 0 ? Double(audio.length) / rate : 0
            }()
            // В локальной сборке без App Sandbox app-scope key может отсутствовать:
            // необязательная закладка не должна отклонять исправную музыку.
            let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            var track = Track(url: url, duration: duration, bookmark: bookmark)
            if let title = try? AudioMetadataFile.read(url, includeArtwork: false).fields[.title], !title.isEmpty {
                track.title = title
            }
            return .success(track)
        } catch { return .failure(error) }
    }

    private final class Counter: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: 0)
        func increment() -> Int {
            value.withLock { value in
                value += 1
                return value
            }
        }
    }
}
