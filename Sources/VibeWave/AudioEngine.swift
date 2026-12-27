import AVFoundation
import CoreAudio
import Foundation
import os
import VibeWaveCore

/// Воспроизведение текущего трека через AVAudioEngine:
/// файл (`scheduleSegment`) или PCM-очередь → AVAudioPlayerNode → ReplayGain → EQ → баланс и громкость → выход.
/// Отвечает также за security-scoped доступ к файлу, перемотку и уровни каналов.
/// Источники без `AVAudioFile` (Ogg) всегда подаются очередью коротких буферов.
/// Очередь и библиотека находятся в PlayerModel.
@MainActor
final class AudioEngine {
    struct Info: Sendable {
        let duration: Double
        let bitrate: Int
        let sampleRate: Double
        let channels: Int
    }

    /// Трек доигран до конца.
    var onFinish: (() -> Void)?
    /// Воспроизведение остановилось само (например, после смены аудиоустройства не удалось продолжить).
    var onFailure: ((Error) -> Void)?
    var onTransition: ((AudioStreamBoundary, TimeInterval) -> Void)?
    var onRecovered: ((TimeInterval) -> Void)?
    var volume: Float = 0.75 { didSet { balance.volume = volume } }
    var pan: Float = 0 { didSet { balance.pan = pan } }
    var equalizer = EqualizerSettings() { didSet { applyEqualizer() } }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let normalizer = AVAudioUnitEQ(numberOfBands: 1)
    private let eq = AVAudioUnitEQ(numberOfBands: EqualizerSettings.frequencies.count)
    /// Промежуточный микшер: его pan и volume применяются на входе основного микшера.
    private let balance = AVAudioMixerNode()
    private let spectrum = AudioSpectrum()
    private var hasSpectrumTap = false
    let outputDevices: AudioOutputDevices
    /// Как только выбирался конкретный выход, смену системного устройства
    /// нужно обрабатывать явно: AU мог уже перестать следовать за macOS.
    private var hasConfiguredOutput = false
    private var source: AudioPCMSource?
    private var sourceURL: URL?
    private var activeInfo: Info?
    private var activeURL: URL?
    private var activeFormat: AVAudioFormat?
    private var plan: AudioStreamPlan?
    private let decodeQueue = DispatchQueue(label: "VibeWave.audio-transition", qos: .userInitiated)
    private var stream: AudioChunkProducer?
    private var transitions: AudioTransitionStream? { stream as? AudioTransitionStream }
    private var decoding = false
    private var streamDone = false
    private var scheduledCount = 0
    private var submittedFrames: AVAudioFramePosition = 0
    private var timelineOrigin: AVAudioFramePosition = 0
    private var accessedURL: URL?
    /// Кадр файла, с которого запланировано воспроизведение (после перемотки).
    private var startFrame: AVAudioFramePosition = 0
    /// Последняя доступная позиция, в том числе после сброса аудиоустройства.
    private var stoppedTime: Double = 0
    /// Отличает актуальное расписание от уже отменённого: завершение старого сегмента игнорируется.
    private var generation = 0
    private(set) var isPlaying = false
    private var configurationObserver: NSObjectProtocol?
    private var tagGainCache: (url: URL, modified: Date?, values: ReplayGainValues?)?

    init(defaults: UserDefaults = .standard) {
        outputDevices = AudioOutputDevices(defaults: defaults)
        engine.attach(player)
        engine.attach(normalizer)
        normalizer.bands[0].bypass = true
        normalizer.bypass = true
        engine.attach(eq)
        engine.attach(balance)
        for (band, frequency) in zip(eq.bands, EqualizerSettings.frequencies) {
            band.filterType = .parametric
            band.frequency = frequency
            band.bandwidth = 1 // октава
            band.bypass = false
        }
        balance.volume = volume
        applyEqualizer()
        // Смена выхода (наушники, AirPods) останавливает движок: восстанавливаем позицию и состояние.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.recoverAfterConfigurationChange() }
        }
        outputDevices.onRouteChange = { [weak self] in self?.recoverAfterConfigurationChange(retryPreferred: true) }
    }

    deinit {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        engine.stop()
        if hasSpectrumTap { balance.removeTap(onBus: 0) }
        if let url = accessedURL { url.stopAccessingSecurityScopedResource() }
    }

    var isLoaded: Bool { activeInfo != nil }
    var duration: Double { activeInfo?.duration ?? 0 }

    var currentTime: Double {
        guard isPlaying, let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime), playerTime.sampleRate > 0 else { return stoppedTime }
        let frame = startFrame + playerTime.sampleTime - timelineOrigin
        stoppedTime = min(duration, max(0, Double(frame) / playerTime.sampleRate))
        return stoppedTime
    }

    nonisolated static func describe(_ file: AudioPCMSource, url: URL) -> Info {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        let bitrate = seconds > 0 ? Int(exactly: (Double(size) * 8 / seconds / 1000).rounded()) ?? 0 : 0
        return Info(duration: seconds, bitrate: bitrate, sampleRate: file.fileFormat.sampleRate,
                    channels: Int(file.fileFormat.channelCount))
    }

    /// Загружает файл вместо текущего (без запуска). Ошибка оставляет движок пустым.
    func load(_ url: URL, plan initialPlan: AudioStreamPlan? = nil) throws -> Info {
        unload()
        do {
            try openNativeFile(url)
            guard let file = source else { throw AudioDecoding.Failure.invalidAudio }
            let info = Self.describe(file, url: url)
            activeInfo = info
            activeURL = url
            activeFormat = file.processingFormat
            plan = initialPlan
            try connectWithPreferredOutput(format: file.processingFormat)
            if let initialPlan = initialPlan, initialPlan.options.usesTransitions {
                stream = AudioTransitionStream(plan: initialPlan, url: url, start: 0)
                startFrame = 0
                applyReplayGain()
            } else {
                schedule(from: 0)
                applyReplayGain()
            }
            return info
        } catch {
            unload()
            throw error
        }
    }

    /// В режиме переходов изменение очереди или EQ обновляет поток без остановки звука.
    /// Полное пересоздание выполняется только при переключении режима переходов/ReplayGain.
    func configurePlayback(_ newPlan: AudioStreamPlan) {
        guard isLoaded, plan != newPlan else { return }
        let previous = plan
        let wasStreaming = transitions != nil
        plan = newPlan
        if let activeStream = transitions, newPlan.options.usesTransitions,
           previous?.current.track.id == newPlan.current.track.id,
           previous?.options == newPlan.options {
            decodeQueue.async { activeStream.update(plan: newPlan) }
            return
        }
        if wasStreaming || newPlan.options.usesTransitions {
            seek(to: currentTime)
        } else {
            applyReplayGain()
        }
    }

    func replenish(_ newPlan: AudioStreamPlan, after ordinal: Int) {
        plan = newPlan
        guard let stream = transitions else { return }
        decodeQueue.async { stream.replenish(after: ordinal, with: newPlan.upcoming) }
    }

    func play() -> Bool {
        guard isLoaded else { return false }
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        isPlaying = true
        if stream != nil {
            if scheduledCount > 0 { player.play() }
            if streamDone && scheduledCount == 0 {
                let current = generation
                DispatchQueue.main.async { [weak self] in self?.segmentFinished(current) }
            } else {
                pump()
            }
        } else {
            player.play()
        }
        return true
    }

    func pause() {
        stoppedTime = currentTime
        player.pause()
        isPlaying = false
        spectrum.reset()
    }

    /// Последний кадр остаётся в расписании, чтобы перемотка в конец завершила трек.
    func seek(to seconds: Double) {
        do {
            try seekInternal(to: seconds)
        } catch {
            onFailure?(error)
        }
    }

    private func seekInternal(to seconds: Double) throws {
        guard let url = activeURL, let rate = activeFormat?.sampleRate else { return }
        let frame = min(AVAudioFramePosition(max(0, min(seconds, duration)) * rate),
                        max(0, AVAudioFramePosition((duration * rate).rounded()) - 1))
        let wasPlaying = isPlaying
        resetSchedule()
        isPlaying = false
        stoppedTime = Double(frame) / rate
        if let plan = plan, plan.options.usesTransitions {
            stream = AudioTransitionStream(plan: plan, url: url, start: frame)
            startFrame = frame
        } else {
            if sourceURL != url { try openNativeFile(url) }
            schedule(from: frame)
        }
        applyReplayGain()
        if wasPlaying, !play() { throw CocoaError(.featureUnsupported) }
    }

    func unload() {
        resetSchedule()
        engine.stop()
        removeSpectrumTap()
        source = nil
        sourceURL = nil
        activeInfo = nil
        activeURL = nil
        activeFormat = nil
        plan = nil
        isPlaying = false
        startFrame = 0
        stoppedTime = 0
        normalizer.bypass = true
        if let url = accessedURL { url.stopAccessingSecurityScopedResource() }
        accessedURL = nil
    }

    /// Отрисовка запрашивает спектр независимо от публикаций PlayerModel.
    func spectrumBands() -> [SpectrumBand] {
        isPlaying ? spectrum.read() : SpectrumBand.silence
    }

    /// Меняет выход только этого движка. Ошибка выбора не перезаписывает
    /// настройки, а воспроизведение восстанавливается на предыдущем выходе.
    func selectOutputDevice(_ uid: String?) throws {
        guard uid != outputDevices.preferredUID || outputDevices.usingSystemFallback else { return }
        let id = outputDevices.id(for: uid)
        if uid != nil && id == nil { throw CocoaError(.featureUnsupported) }
        let time = currentTime
        let wasPlaying = isPlaying
        do {
            if let format = activeFormat {
                try connectAndStart(format: format, output: id)
                try restorePlayback(at: time, wasPlaying: wasPlaying)
            } else {
                try applyOutputDevice(id)
            }
            outputDevices.savePreference(uid)
            outputDevices.usingSystemFallback = false
        } catch {
            if let format = activeFormat {
                do {
                    try connectWithPreferredOutput(format: format)
                    try restorePlayback(at: time, wasPlaying: wasPlaying)
                } catch {
                    onFailure?(error)
                }
            }
            throw error
        }
    }

    // MARK: Внутреннее

    private func applyOutputDevice(_ id: AudioDeviceID?) throws {
        guard id != nil || hasConfiguredOutput else { return }
        guard let target = id ?? AudioOutputDevices.systemDefaultID() else {
            throw CocoaError(.featureUnsupported)
        }
        let unit = engine.outputNode.auAudioUnit
        if unit.deviceID != target { try unit.setDeviceID(target) }
        hasConfiguredOutput = true
    }

    private func connectWithPreferredOutput(format: AVAudioFormat) throws {
        let uid = outputDevices.preferredUID
        let id = outputDevices.id(for: uid)
        do {
            try connectAndStart(format: format, output: id)
            outputDevices.usingSystemFallback = uid != nil && id == nil
        } catch where id != nil {
            audioEngineLogger.error("Could not start on preferred audio output: \(error.localizedDescription)")
            try connectAndStart(format: format, output: nil)
            outputDevices.usingSystemFallback = true
        }
    }

    private func connectAndStart(format: AVAudioFormat, output: AudioDeviceID?) throws {
        engine.stop()
        removeSpectrumTap()
        try applyOutputDevice(output)
        let hardwareFormat = engine.outputNode.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw CocoaError(.featureUnsupported)
        }
        engine.connect(balance, to: engine.mainMixerNode, format: nil)
        balance.volume = volume
        balance.pan = pan
        engine.connect(player, to: normalizer, format: format)
        engine.connect(normalizer, to: eq, format: format)
        engine.connect(eq, to: balance, format: format)
        // При смене выхода могут измениться частота и число каналов.
        // Подключаем отвод после настройки формата всего графа.
        let spectrumInput = spectrum.input
        balance.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in spectrumInput.append(buffer) }
        hasSpectrumTap = true
        engine.prepare()
        try engine.start()
    }

    private func removeSpectrumTap() {
        guard hasSpectrumTap else { return }
        balance.removeTap(onBus: 0)
        hasSpectrumTap = false
    }

    private func openNativeFile(_ url: URL) throws {
        source = nil
        sourceURL = nil
        if let accessedURL = accessedURL { accessedURL.stopAccessingSecurityScopedResource() }
        accessedURL = url.startAccessingSecurityScopedResource() ? url : nil
        source = try AudioDecoding.open(url)
        sourceURL = url
    }

    private func applyReplayGain() {
        guard transitions == nil, let plan = plan, let url = activeURL, plan.options.replayGain != .off else {
            normalizer.bypass = true
            return
        }
        let values = plan.current.cachedGain ?? taggedReplayGain(url)
        let gain = plan.options.gain(values ?? ReplayGainValues(), equalizer: plan.equalizer)
        normalizer.globalGain = Float(gain)
        normalizer.bypass = gain == 0
    }

    /// Теги ReplayGain текущего файла. `configurePlayback` вызывается при каждом изменении
    /// очереди, поэтому файл перечитывается, только если сменился адрес или дата изменения
    /// (запись тегов заменяет файл и сбрасывает кэш).
    private func taggedReplayGain(_ url: URL) -> ReplayGainValues? {
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cached = tagGainCache, cached.url == url, cached.modified == modified { return cached.values }
        let values = try? AudioMetadataFile.read(url, includeArtwork: false).replayGain
        tagGainCache = (url, modified, values)
        return values
    }

    private func resetSchedule() {
        let waitForFeeder = decoding && (stream is AudioSourceFeeder)
        generation += 1
        player.stop()
        spectrum.reset()
        stream = nil
        decoding = false
        streamDone = false
        scheduledCount = 0
        submittedFrames = 0
        timelineOrigin = 0
        // Дожидаемся завершения активного чтения AudioSourceFeeder на decodeQueue,
        // чтобы не обращаться к потоконебезопасному OggAudioSource одновременно из двух потоков.
        if waitForFeeder { decodeQueue.sync {} }
    }

    /// Поддерживает очередь коротких буферов. Время UI и текущий трек
    /// меняются при проигранной границе, а не при её декодировании.
    private func pump() {
        guard isPlaying, let stream = stream, !decoding, !streamDone, scheduledCount < 6 else { return }
        let current = generation
        let capacity = 6 - scheduledCount
        decoding = true
        decodeQueue.async { [weak self] in
            let result = Result { try stream.produce(maximum: capacity) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, current == self.generation else { return }
                self.decoding = false
                switch result {
                case .failure(let error):
                    self.pause()
                    self.resetSchedule()
                    self.onFailure?(error)
                case .success(let batch):
                    self.streamDone = batch.done
                    for chunk in batch.chunks { self.enqueue(chunk, generation: current) }
                    if self.isPlaying && self.scheduledCount > 0 && !self.player.isPlaying { self.player.play() }
                    if self.streamDone && self.scheduledCount == 0 { self.segmentFinished(current) }
                    else { self.pump() }
                }
            }
        }
    }

    private func enqueue(_ chunk: AudioTransitionStream.Chunk, generation current: Int) {
        submittedFrames += AVAudioFramePosition(chunk.buffer.frameLength)
        let frameEnd = submittedFrames
        let boundary = chunk.boundary
        scheduledCount += 1
        player.scheduleBuffer(chunk.buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.bufferFinished(current, frameEnd: frameEnd, boundary: boundary) }
        }
    }

    private func bufferFinished(_ current: Int, frameEnd: AVAudioFramePosition, boundary: AudioStreamBoundary?) {
        guard generation == current else { return }
        scheduledCount -= 1
        if let boundary = boundary {
            activeInfo = boundary.info
            activeURL = boundary.url
            timelineOrigin = frameEnd
            startFrame = boundary.consumed
            stoppedTime = Double(boundary.consumed) / (activeFormat?.sampleRate ?? boundary.info.sampleRate)
            onTransition?(boundary, stoppedTime)
        }
        if streamDone && scheduledCount == 0 { segmentFinished(current) }
        else { pump() }
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let source = source else { return }
        guard let file = source as? AVAudioFile else {
            resetSchedule()
            startFrame = max(0, min(frame, source.length))
            stream = AudioSourceFeeder(source: source, start: startFrame)
            return
        }
        generation += 1
        let current = generation
        player.stop()
        startFrame = max(0, min(frame, file.length))
        // scheduleSegment принимает UInt32 кадров. У длинного WAV/CAF
        // планируем несколько смежных участков и ждём только последний.
        let length = file.length
        var offset = startFrame
        while offset < length {
            let count = min(length - offset, AVAudioFramePosition(AVAudioFrameCount.max))
            let last = offset + count == length
            player.scheduleSegment(file, startingFrame: offset, frameCount: AVAudioFrameCount(count),
                                   at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard last else { return }
                DispatchQueue.main.async { [weak self] in self?.segmentFinished(current) }
            }
            offset += count
        }
    }

    private func segmentFinished(_ finished: Int) {
        guard finished == generation, isPlaying else { return }
        isPlaying = false
        stoppedTime = duration
        onFinish?()
    }

    private func applyEqualizer() {
        eq.bypass = !equalizer.enabled
        eq.globalGain = equalizer.preamp
        for (band, gain) in zip(eq.bands, equalizer.gains) { band.gain = gain }
    }

    private func restorePlayback(at time: Double, wasPlaying: Bool) throws {
        isPlaying = false
        try seekInternal(to: time)
        if wasPlaying {
            guard play() else { throw CocoaError(.featureUnsupported) }
            onRecovered?(time)
        }
    }

    private func recoverAfterConfigurationChange(retryPreferred: Bool = false) {
        guard let format = activeFormat else { return }
        let preferred = outputDevices.id(for: outputDevices.preferredUID)
        let fallback = outputDevices.usingSystemFallback && !retryPreferred
        let target = (fallback ? nil : preferred) ?? (hasConfiguredOutput ? AudioOutputDevices.systemDefaultID() : nil)
        // Смена устройства сама может прислать уведомление после успешного запуска.
        // Если выход уже правильный и граф работает, второй перезапуск не нужен.
        if engine.isRunning && (target == nil || target == engine.outputNode.auAudioUnit.deviceID) {
            outputDevices.usingSystemFallback = outputDevices.preferredUID != nil && (preferred == nil || fallback)
            return
        }
        let time = currentTime
        let wasPlaying = isPlaying
        do {
            try connectWithPreferredOutput(format: format)
            try restorePlayback(at: time, wasPlaying: wasPlaying)
        } catch {
            stoppedTime = time
            onFailure?(error)
        }
    }
}

private let audioEngineLogger = Logger(subsystem: "local.vibewave.player", category: "audio")
