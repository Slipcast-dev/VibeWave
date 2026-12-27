import AppKit
import Combine
import MediaPlayer
import os

/// Системные команды относятся к активному источнику Now Playing.
@MainActor
final class MediaKeyControls {
    private weak var model: PlayerModel?
    private let commands = MPRemoteCommandCenter.shared()
    private let nowPlaying = MPNowPlayingInfoCenter.default()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var observation: AnyCancellable?
    private var metadataObservation: AnyCancellable?
    private var artworkImage: NSImage?
    private var artworkItem: MPMediaItemArtwork?
    private var hasPlayed = false
    private let isActive = OSAllocatedUnfairLock(initialState: false)
    private var lastPublished: (trackID: UUID, title: String, playing: Bool, duration: Double, position: Double, timestamp: Date)?

    init(model: PlayerModel) { self.model = model }

    deinit {
        let registered = targets
        let center = nowPlaying
        let cleanup = {
            for (command, target) in registered {
                command.removeTarget(target)
                command.isEnabled = false
            }
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }
        if Thread.isMainThread { cleanup() } else { DispatchQueue.main.async(execute: DispatchWorkItem(block: cleanup)) }
    }

    func start() {
        guard let model = model, observation == nil else { return }
        register(commands.togglePlayPauseCommand) { model, _ in model.toggle() }
        register(commands.playCommand) { model, _ in if !model.playing { model.toggle() } }
        register(commands.pauseCommand) { model, _ in if model.playing { model.toggle() } }
        register(commands.stopCommand) { model, _ in model.stop() }
        register(commands.nextTrackCommand) { model, _ in model.next() }
        register(commands.previousTrackCommand) { model, _ in model.previous() }
        register(commands.changePlaybackPositionCommand) { model, event in
            if let seek = event as? MPChangePlaybackPositionCommandEvent, seek.positionTime.isFinite {
                model.seek(seek.positionTime)
            }
        }
        observation = Publishers.CombineLatest3(model.$current, model.$playing, model.clock.$position)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish() }
        metadataObservation = model.trackPresentation.$currentMetadata
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish(force: true) }
        publish()
    }

    func stop() {
        guard observation != nil else { return }
        observation = nil
        metadataObservation = nil
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
        clear()
    }

    private func register(_ command: MPRemoteCommand, handler: @escaping (PlayerModel, MPRemoteCommandEvent) -> Void) {
        command.isEnabled = false
        let activeFlag = isActive
        let token = command.addTarget { [weak self] event in
            guard activeFlag.withLock({ $0 }) else { return .noActionableNowPlayingItem }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.hasPlayed, let model = self.model, model.current != nil else { return }
                handler(model, event)
            }
            return .success
        }
        targets.append((command, token))
    }

    private func publish(force: Bool = false) {
        guard let model = model, let track = model.current else { clear(); return }
        hasPlayed = hasPlayed || model.playing
        guard hasPlayed else { return } // Восстановленная пауза не захватывает медиаклавиши при запуске.
        isActive.withLock { $0 = true }
        for (command, _) in targets where !command.isEnabled { command.isEnabled = true }

        let presentation = model.trackPresentation
        let metadata = presentation.currentMetadata
        let title = metadata.fields[.title] ?? track.title
        let now = Date()
        if !force, let last = lastPublished,
           last.trackID == track.id,
           last.title == title,
           last.playing == model.playing,
           abs(last.duration - model.duration) < 0.5 {
            let expected = last.playing ? last.position + now.timeIntervalSince(last.timestamp) : last.position
            if abs(model.position - expected) < 1.5 { return }
        }

        let image = presentation.artwork
        if artworkImage !== image {
            artworkImage = image
            // Обработчик MediaPlayer может выполняться вне главного потока.
            // Передаём ему неизменяемый CGImage, а не разделяем NSImage с интерфейсом.
            artworkItem = image.flatMap { image in
                var rect = CGRect(origin: .zero, size: image.size)
                guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
                return MPMediaItemArtwork(boundsSize: rect.size) { size in NSImage(cgImage: source, size: size) }
            }
        }
        lastPublished = (track.id, title, model.playing, model.duration, model.position, now)
        var content: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: model.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.position,
            MPNowPlayingInfoPropertyPlaybackRate: model.playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        content[MPMediaItemPropertyArtist] = metadata.fields[.artist]
        content[MPMediaItemPropertyAlbumTitle] = metadata.fields[.album]
        content[MPMediaItemPropertyArtwork] = artworkItem
        nowPlaying.nowPlayingInfo = content
        let state: MPNowPlayingPlaybackState = model.playing ? .playing : .paused
        if nowPlaying.playbackState != state { nowPlaying.playbackState = state }
    }

    private func clear() {
        isActive.withLock { $0 = false }
        lastPublished = nil
        guard hasPlayed else { return }
        hasPlayed = false
        artworkImage = nil
        artworkItem = nil
        for (command, _) in targets { command.isEnabled = false }
        nowPlaying.nowPlayingInfo = nil
        nowPlaying.playbackState = .stopped
    }
}
