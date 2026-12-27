import Combine
import Foundation
import os
import VibeWaveCore

/// Строка общего списка: трек и источник, к которому относятся действия с ним.
struct LibraryEntry: Identifiable, Sendable {
    let track: Track
    let sourceID: UUID?
    var id: UUID { track.id }
}

/// Раздел режима «По плейлистам»: плейлист, папка или музыка вне плейлистов (id == nil).
struct LibrarySection: Identifiable {
    enum Kind { case playlist, folder, loose }
    let sourceID: UUID?
    let kind: Kind
    let title: String
    let tracks: [Track]
    var id: String { sourceID?.uuidString ?? "loose" }
}

/// Откуда строится очередь: конкретный источник или общий список «Вся музыка».
enum PlaybackSource: Equatable, Codable {
    case container(UUID?)
    case library
    case snapshot
}

/// Состояние плеера и библиотеки для SwiftUI. Всё состояние живёт на главном потоке,
/// фоновые задачи возвращают результаты через DispatchQueue.main.
///
/// Части модели разнесены по файлам:
/// - `PlayerModel.swift` — состояние, загрузка/сохранение, производные списки;
/// - `PlayerModel+Library.swift` — плейлисты, папки и перестановка треков;
/// - `PlayerModel+Import.swift` — добавление файлов и папок, прогресс и отмена;
/// - `PlayerModel+Playback.swift` — очередь воспроизведения и управление `AudioEngine`.
@MainActor
final class PlayerModel: NSObject, ObservableObject {
    @Published var playlists: [Playlist] = [] { didSet { libraryChanged() } }
    @Published var folders: [MusicFolder] = [] {
        didSet {
            libraryChanged()
            updateFolderMonitors()
        }
    }
    let watchFolders: Bool
    var folderMonitors: [UUID: FolderMonitor] = [:]
    var pendingFolderScans: Set<UUID> = []
    /// Ручной порядок раздела «Вся музыка» без группировки.
    @Published var libraryOrder: [UUID] = [] { didSet { libraryChanged() } }
    /// Группировка общего списка по плейлистам и папкам; влияет и на очередь.
    @Published var groupByPlaylists = UserDefaults.standard.bool(forKey: "library.grouped") {
        didSet {
            cachedLibraryQueueTracks = nil
            UserDefaults.standard.set(groupByPlaylists, forKey: "library.grouped")
            if playbackSource == .library { refreshPlaybackQueue() }
            scheduleQueries()
        }
    }
    /// nil — раздел «Вся музыка»; иначе ID плейлиста или папки.
    @Published var selectedID: UUID? { didSet { scheduleQueries() } }
    @Published var openTracks: [Track] = [] { didSet { libraryChanged() } }
    @Published var smartPlaylists: [SmartPlaylist] = [] { didSet { scheduleQueries() } }
    @Published var searchText = "" { didSet { scheduleQueries() } }
    @Published var searchScope: SearchScope { didSet { scheduleQueries() } }
    @Published var searchFilter = LibraryQuery() { didSet { scheduleQueries() } }
    @Published var queryReady = false
    @Published var hasQueryResultsSnapshot = false
    @Published var isQueryUpdating = false
    var queryResultContext: QueryResultContext?
    @Published var queryResults: [QueryRecord] = []
    @Published var smartCounts: [UUID: Int] = [:]
    @Published var searchOptions: SearchOptions {
        didSet {
            if let data = try? JSONEncoder().encode(searchOptions) { playbackDefaults.set(data, forKey: "search.options") }
            scheduleQueries()
        }
    }
    var queryTask: Task<Void, Never>?
    var queryTags: [URL: [AudioTagField: String]] = [:]
    let trackPresentation = TrackPresentation()
    var upNext: [Track] = []
    @Published var current: Track?
    @Published var playing = false
    @Published var restorePlaybackOnLaunch: Bool {
        didSet {
            guard restorePlaybackOnLaunch != oldValue else { return }
            playbackDefaults.set(restorePlaybackOnLaunch, forKey: "playback.restoreSession")
            if restorePlaybackOnLaunch { savePlaybackSession() }
            else { clearPlaybackSession() }
        }
    }
    @Published var shuffleEnabled: Bool {
        didSet {
            guard shuffleEnabled != oldValue else { return }
            playbackDefaults.set(shuffleEnabled, forKey: "playback.shuffle")
            if shuffleEnabled, let current = current {
                shuffleOrder.reset(queue.map(\.id), startingAt: current.id)
            } else {
                shuffleOrder = ShuffleOrder()
            }
            configureAudio()
        }
    }
    @Published var playlistFileOptions: PlaylistFileOptions {
        didSet {
            if let data = try? JSONEncoder().encode(playlistFileOptions) {
                playbackDefaults.set(data, forKey: "playlist.fileOptions")
            }
        }
    }
    @Published var listeningOptions: ListeningOptions {
        didSet {
            if let data = try? JSONEncoder().encode(listeningOptions) {
                playbackDefaults.set(data, forKey: "listening.options")
            }
            if oldValue.enabled != listeningOptions.enabled {
                listeningSession.suspend()
                if playing { resumeListening(at: engine.currentTime) }
            }
            if oldValue.retentionDays != listeningOptions.retentionDays { pruneListeningHistory() }
        }
    }
    @Published private(set) var listeningActivity = ListeningActivity() { didSet { scheduleQueries() } }
    @Published var repeatMode: RepeatMode {
        didSet {
            playbackDefaults.set(repeatMode.rawValue, forKey: "playback.repeat")
            configureAudio()
        }
    }
    @Published var audioOptions: AudioPlaybackOptions {
        didSet {
            var validated = audioOptions
            validated.validate()
            if validated != audioOptions {
                audioOptions = validated
                return
            }
            if let data = try? JSONEncoder().encode(audioOptions) { playbackDefaults.set(data, forKey: "playback.audio") }
            configureAudio()
        }
    }
    @Published var gainProgress: (done: Int, total: Int)?
    @Published var gainReport: String?
    @Published var gainJob: ImportJob?
    let gainStore: ReplayGainStore
    let userEqualizerPresets: EqualizerPresetLibrary
    /// Позиция меняется четыре раза в секунду. Она хранится в отдельном объекте,
    /// чтобы тики не перерисовывали список треков и другие представления модели.
    let clock = PlaybackClock()
    var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published var duration: Double = 0
    @Published var volume: Double = 0.75 {
        didSet {
            engine.volume = muted ? 0 : Float(volume)
            playbackDefaults.set(volume, forKey: "playback.volume")
        }
    }
    @Published var muted = false {
        didSet {
            engine.volume = muted ? 0 : Float(volume)
            playbackDefaults.set(muted, forKey: "playback.muted")
        }
    }
    /// Баланс каналов: -1 левый, 0 центр, 1 правый.
    @Published var balance: Double = 0 {
        didSet {
            engine.pan = Float(balance)
            playbackDefaults.set(balance, forKey: "playback.balance")
        }
    }
    /// Эквалайзер применяется сразу, в том числе к играющему треку, и сохраняется в настройках.
    @Published var equalizer = PlayerModel.loadEqualizer() {
        didSet {
            engine.equalizer = equalizer
            if audioOptions.replayGain != .off { configureAudio() }
            if let data = try? JSONEncoder().encode(equalizer) { UserDefaults.standard.set(data, forKey: Self.equalizerKey) }
        }
    }
    static let equalizerKey = "equalizer"
    /// Сведения о текущем файле для ЖК-панели.
    @Published var currentBitrate = 0
    @Published var currentSampleRate = 0.0
    @Published var currentChannels = 0
    @Published var error: String?
    @Published var tagEditorRequest: TagEditorRequest?
    @Published var writingTags = false
    /// Идёт фоновое добавление или сканирование; одновременно выполняется одна задача.
    @Published var importing = false
    @Published var importProgress: ImportProgress?

    let engine: AudioEngine
    let playbackSessionStore: PlaybackSessionStore
    var importJob: ImportJob?
    var timer: AnyCancellable?
    var queue: [Track] = []
    var shuffleOrder = ShuffleOrder()
    private let playbackDefaults: UserDefaults
    private let listeningStore: ListeningActivityStore
    private var listeningStoreReadable = true
    var listeningSession = ListeningSession()
    var playbackSource: PlaybackSource = .container(nil)
    var librarySectionStart: String?
    private let store: LibraryStore
    private var cachedLibraryEntries: [LibraryEntry]?
    private var cachedLibraryQueueTracks: [Track]?
    var suppressQueryScheduling = false
    // После ошибки чтения не перезаписываем повреждённую библиотеку молча.
    private var canSave = true

    override convenience init() {
        self.init(supportDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                  watchFolders: true)
    }

    /// Отдельный каталог позволяет проверять переносы и миграцию, не трогая библиотеку пользователя.
    init(supportDirectory support: URL, playbackDefaults: UserDefaults = .standard, watchFolders: Bool = false) {
        self.playbackDefaults = playbackDefaults
        self.watchFolders = watchFolders
        restorePlaybackOnLaunch = playbackDefaults.bool(forKey: "playback.restoreSession")
        playbackSessionStore = PlaybackSessionStore(url: support.appendingPathComponent("VibeWave/playback-session.json"))
        userEqualizerPresets = EqualizerPresetLibrary(defaults: playbackDefaults)
        gainStore = ReplayGainStore(url: support.appendingPathComponent("VibeWave/replaygain.json"))
        var audio = playbackDefaults.data(forKey: "playback.audio")
            .flatMap { try? JSONDecoder().decode(AudioPlaybackOptions.self, from: $0) } ?? AudioPlaybackOptions()
        audio.validate()
        audioOptions = audio
        let search = playbackDefaults.data(forKey: "search.options")
            .flatMap { try? JSONDecoder().decode(SearchOptions.self, from: $0) } ?? SearchOptions()
        searchOptions = search
        searchScope = search.scope
        playlistFileOptions = playbackDefaults.data(forKey: "playlist.fileOptions")
            .flatMap { try? JSONDecoder().decode(PlaylistFileOptions.self, from: $0) } ?? PlaylistFileOptions()
        var history = playbackDefaults.data(forKey: "listening.options")
            .flatMap { try? JSONDecoder().decode(ListeningOptions.self, from: $0) } ?? ListeningOptions()
        history.thresholdSeconds = min(300, max(1, history.thresholdSeconds))
        if ![0, 7, 30, 90, 365].contains(history.retentionDays) { history.retentionDays = 90 }
        listeningOptions = history
        listeningStore = ListeningActivityStore(url: support.appendingPathComponent("VibeWave/listening.json"))
        shuffleEnabled = playbackDefaults.bool(forKey: "playback.shuffle")
        repeatMode = playbackDefaults.string(forKey: "playback.repeat").flatMap(RepeatMode.init(rawValue:)) ?? .off
        store = LibraryStore(url: support.appendingPathComponent("VibeWave/library.json"))
        engine = AudioEngine(defaults: playbackDefaults)
        super.init()
        if let saved = playbackDefaults.object(forKey: "playback.volume") as? Double, saved.isFinite {
            volume = min(1, max(0, saved))
        }
        muted = playbackDefaults.bool(forKey: "playback.muted")
        if let saved = playbackDefaults.object(forKey: "playback.balance") as? Double, saved.isFinite {
            balance = min(1, max(-1, saved))
        }
        engine.volume = muted ? 0 : Float(volume)
        engine.pan = Float(balance)
        engine.equalizer = equalizer
        engine.onFinish = { [weak self] in self?.trackFinished() }
        engine.onFailure = { [weak self] error in self?.playbackLost(error) }
        engine.onTransition = { [weak self] boundary, position in self?.trackTransitioned(boundary, position: position) }
        engine.onRecovered = { [weak self] position in self?.resumeListening(at: position) }
        // Отложенная запись другого экземпляра модели должна попасть на диск до чтения.
        PersistenceQueue.shared.flush()
        suppressQueryScheduling = true
        do {
            // При первом запуске нового имени читаем прежнюю библиотеку без её удаления.
            if !FileManager.default.fileExists(atPath: store.url.path) {
                let legacy = LibraryStore(url: support.appendingPathComponent("Tiho/library.json"))
                playlists = try legacy.load()
                if !playlists.isEmpty { try store.save(playlists) }
            } else {
                apply(try store.loadSnapshot())
                backUpLibrary()
            }
            selectedID = nil
        } catch where LibraryStore.isDamaged(error) {
            recoverDamagedLibrary()
        } catch {
            canSave = false
            self.error = strings.errorLibraryRead(error.localizedDescription)
        }
        do {
            listeningActivity = try listeningStore.load()
            pruneListeningHistory()
        } catch {
            listeningStoreReadable = false
            self.error = "\(strings.listeningHistory)\n\(error.localizedDescription)"
        }
        suppressQueryScheduling = false
        scheduleQueries()
    }

    private func apply(_ snapshot: LibrarySnapshot) {
        playlists = snapshot.playlists
        folders = snapshot.folders
        libraryOrder = snapshot.order
        smartPlaylists = snapshot.smartPlaylists
    }

    /// Резервная копия последней прочитанной без ошибок библиотеки.
    private func backUpLibrary() {
        let store = store
        PersistenceQueue.shared.write(store.backupURL, onError: { error in
            libraryLogger.error("Could not back up library: \(error.localizedDescription)")
        }) { try store.backUp() }
    }

    /// Повреждённый JSON переносится рядом с новым именем (не удаляется), библиотека
    /// берётся из резервной копии или начинается пустой. Запись снова разрешена.
    private func recoverDamagedLibrary() {
        do {
            let recovery = try store.recoverFromDamage()
            if let snapshot = recovery.snapshot { apply(snapshot) }
            selectedID = nil
            error = strings.errorLibraryRecovered(recovery.damagedCopy.lastPathComponent, recovery.snapshot != nil)
            libraryLogger.error("Damaged library moved to \(recovery.damagedCopy.lastPathComponent, privacy: .public)")
        } catch {
            canSave = false
            self.error = strings.errorLibraryRead(error.localizedDescription)
        }
    }

    /// Состояние в памяти меняется сразу, файл записывается в фоне.
    func saveListeningActivity(_ activity: ListeningActivity) {
        guard activity != listeningActivity else { return }
        guard listeningStoreReadable else {
            error = strings.listeningReadOnly
            return
        }
        listeningActivity = activity
        let store = listeningStore
        PersistenceQueue.shared.write(store.url, onError: { [weak self] error in
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.error = "\(self.strings.listeningHistory)\n\(message)"
            }
        }) { try store.save(activity) }
    }

    /// Снимок собирается на главном потоке, кодирование и запись выполняются в фоне.
    func save() {
        guard canSave else { return }
        // Временные треки вне плейлистов не сохраняются, поэтому их нет и в порядке.
        let persistent = Set(playlists.flatMap(\.tracks).map(\.id) + folders.flatMap(\.tracks).map(\.id))
        let snapshot = LibrarySnapshot(playlists: playlists, folders: folders, order: libraryOrder.filter(persistent.contains),
                                       smartPlaylists: smartPlaylists)
        let store = store
        PersistenceQueue.shared.write(store.url, onError: { [weak self] error in
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.error = self.strings.errorLibrarySave(message)
            }
        }) { try store.save(snapshot) }
    }

    private static func loadEqualizer() -> EqualizerSettings {
        guard let data = UserDefaults.standard.data(forKey: equalizerKey),
              let settings = try? JSONDecoder().decode(EqualizerSettings.self, from: data) else { return EqualizerSettings() }
        return settings
    }

    /// Строки на текущем языке интерфейса для сообщений и диалогов модели.
    var strings: Strings { LanguageSettings.shared.strings }

    // MARK: Выбор и производные списки

    var selected: Playlist? { playlists.first { $0.id == selectedID } }
    var selectedFolder: MusicFolder? { folders.first { $0.id == selectedID } }
    var isLibrarySelected: Bool { selectedID == nil || (selected == nil && selectedFolder == nil && selectedSmart == nil) }
    var selectedTitle: String { selected?.name ?? selectedFolder?.name ?? selectedSmart?.name ?? strings.allMusic }
    var visibleTracks: [Track] {
        if let playlist = selected { return playlist.tracks }
        if let folder = selectedFolder { return folder.tracks }
        if selectedSmart != nil { return [] }
        return libraryQueueTracks
    }

    func isFolder(_ id: UUID?) -> Bool { id.map { id in folders.contains { $0.id == id } } ?? false }
    func isPlaylist(_ id: UUID?) -> Bool { id.map { id in playlists.contains { $0.id == id } } ?? false }

    /// Производный список кэшируется до следующего изменения источников:
    /// представления читают его при каждой перерисовке.
    private func libraryChanged() {
        cachedLibraryEntries = nil
        cachedLibraryQueueTracks = nil
        scheduleQueries()
    }

    /// Все уникальные файлы библиотеки в ручном порядке.
    var libraryEntries: [LibraryEntry] {
        if let cached = cachedLibraryEntries { return cached }
        let entries = buildLibraryEntries()
        cachedLibraryEntries = entries
        return entries
    }

    private func buildLibraryEntries() -> [LibraryEntry] {
        var seenIDs = Set<UUID>()
        var seenURLs = Set<URL>()
        var entries: [LibraryEntry] = []
        func add(_ tracks: [Track], from source: UUID?) {
            for track in tracks where seenIDs.insert(track.id).inserted && seenURLs.insert(track.url.standardizedFileURL).inserted {
                entries.append(LibraryEntry(track: track, sourceID: source))
            }
        }
        add(openTracks, from: nil)
        for playlist in playlists { add(playlist.tracks, from: playlist.id) }
        for folder in folders { add(folder.tracks, from: folder.id) }
        return ManualOrder.arrange(entries, order: libraryOrder, id: \.id)
    }

    var librarySections: [LibrarySection] {
        playlists.map { LibrarySection(sourceID: $0.id, kind: .playlist, title: $0.name, tracks: $0.tracks) }
            + folders.map { LibrarySection(sourceID: $0.id, kind: .folder, title: $0.name, tracks: $0.tracks) }
            + [LibrarySection(sourceID: nil, kind: .loose, title: strings.outsidePlaylists, tracks: openTracks)]
    }

    /// Очередь раздела «Вся музыка» совпадает с тем, что видно на экране.
    var libraryQueueTracks: [Track] {
        if let cached = cachedLibraryQueueTracks { return cached }
        let tracks = libraryQueue(startingSection: nil)
        cachedLibraryQueueTracks = tracks
        return tracks
    }

    /// В режиме «По плейлистам» очередь начинается с раздела, где запущен трек:
    /// копия трека в другом плейлисте не подменяет его соседей.
    func libraryQueue(startingSection: String?) -> [Track] {
        guard groupByPlaylists else { return libraryEntries.map(\.track) }
        var sections = librarySections
        if let start = startingSection, let index = sections.firstIndex(where: { $0.id == start }) {
            sections = Array(sections[index...] + sections[..<index])
        }
        var seen = Set<UUID>()
        return sections.flatMap(\.tracks).filter { seen.insert($0.id).inserted }
    }

    // MARK: Источники

    func tracks(in sourceID: UUID?) -> [Track]? {
        guard let id = sourceID else { return openTracks }
        return playlists.first(where: { $0.id == id })?.tracks ?? folders.first(where: { $0.id == id })?.tracks
    }

    /// Временная очередь, плейлисты и папки обновляются раздельно.
    func replaceTracks(_ tracks: [Track], in sourceID: UUID?) {
        if let id = sourceID {
            if let index = playlists.firstIndex(where: { $0.id == id }) { playlists[index].tracks = tracks }
            else if let index = folders.firstIndex(where: { $0.id == id }) { folders[index].tracks = tracks }
        } else { openTracks = tracks }
    }
}

private let libraryLogger = Logger(subsystem: "local.vibewave.player", category: "library")
