import AppKit
import SwiftUI
import VibeWaveCore

/// Панель плеера в стиле Windows 95: табло со временем и индикатором уровня,
/// поле с бегущей строкой, сведения о файле, громкость, баланс, позиция
/// и кнопки управления. Работает поверх PlayerModel.
@MainActor
struct ClassicPlayerPanel: View {
    @ObservedObject var model: PlayerModel
    let theme: PlayerTheme
    let compact: Bool
    @ObservedObject private var presentation: TrackPresentation
    @ObservedObject private var preferences = SettingsPreferences.shared
    @AppStorage("classic.remainingTime") private var showRemaining = false
    @State private var showEqualizer = false
    @State private var managesPresets = false
    @ObservedObject private var languages = LanguageSettings.shared
    private var s: Strings { languages.strings }

    init(model: PlayerModel, theme: PlayerTheme, compact: Bool = false) {
        self.model = model
        self.theme = theme
        self.compact = compact
        _presentation = ObservedObject(wrappedValue: model.trackPresentation)
    }

    var body: some View {
        VStack(spacing: 6) {
            if !compact {
                HStack(alignment: .top, spacing: 6) {
                    display
                    VStack(alignment: .leading, spacing: 5) {
                        Marquee(text: marqueeText, trackID: model.current?.id, active: model.playing).frame(height: 18)
                            .background(theme.background).retroBevel(theme, sunken: true)
                        info
                        HStack(spacing: 6) {
                            Button { model.muted.toggle() } label: {
                                Image(systemName: model.muted ? "speaker.slash" : "speaker.wave.1")
                                    .font(.system(size: 10))
                            }
                            .buttonStyle(.plain)
                            .help(muteLabel)
                            .accessibilityLabel(muteLabel)
                            RetroSlider(value: $model.volume, theme: theme)
                                .frame(minWidth: 70).help(s.volume).accessibilityLabel(s.volume)
                            Text(s.balanceShort).font(.custom("Arial", size: 10).weight(.bold)).help(s.balance)
                            RetroSlider(value: $model.balance, range: -1...1, theme: theme, doubleTapValue: 0)
                                .frame(width: 56).help(s.balanceHelp).accessibilityLabel(s.balance)
                        }
                    }
                    if preferences.showArtwork, let artwork = presentation.artwork {
                        Image(nsImage: artwork).resizable().scaledToFit()
                            .frame(width: 60, height: 60).accessibilityLabel(s.trackArtwork)
                    }
                }
                PositionSlider(model: model, clock: model.clock, duration: model.duration, theme: theme)
                    .id(model.current?.id)
                    .disabled(model.current == nil).accessibilityLabel(s.position)
            }
            controls
        }
        .padding(7)
        .background(theme.panel).retroBevel(theme)
        .sheet(isPresented: $managesPresets) {
            EqualizerPresetsDialog(model: model, library: model.userEqualizerPresets)
        }
    }

    private var muteLabel: String { model.muted ? s.unmuteSound : s.muteSound }

    // MARK: ЖК-экран

    private var display: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                VStack(spacing: 5) {
                    Image(systemName: statusIcon).font(.system(size: 9, weight: .black))
                        .foregroundColor(model.current == nil ? theme.shadow : theme.accent)
                    Text(channelIndicator)
                        .font(.custom("Arial", size: 8).weight(.bold)).foregroundColor(theme.secondary)
                        .lineLimit(1).fixedSize()
                }.frame(width: 16)
                Button { showRemaining.toggle() } label: {
                    TimeReadout(clock: model.clock, loaded: model.current != nil, duration: model.duration,
                                showRemaining: showRemaining)
                        .font(.custom("Arial", size: 28).weight(.bold)).monospacedDigit()
                        .foregroundColor(model.current == nil ? theme.shadow : theme.foreground)
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).help(s.timeHelp)
            }
            SpectrumView(isPlaying: model.playing, readSpectrum: model.engine.spectrumBands, theme: theme)
                .frame(height: 20)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(width: 168, height: 78, alignment: .leading)
        .background(theme.background).retroBevel(theme, sunken: true)
    }

    private var statusIcon: String {
        if model.current == nil { return "stop.fill" }
        return model.playing ? "play.fill" : "pause.fill"
    }

    private var marqueeText: String {
        guard let track = model.current else { return s.idleMarquee }
        let number = model.displayedTracks.firstIndex(where: { $0.id == track.id }).map { "\($0 + 1). " } ?? ""
        return "\(number)\(model.displayTitle(for: track)) (\(timeLabel(track.duration)))"
    }

    private var channelIndicator: String {
        switch model.currentChannels {
        case 0: return "  "
        case 1: return "MO"
        case 2: return "ST"
        default: return "MC"
        }
    }

    private var info: some View {
        HStack(spacing: 5) {
            field(model.currentBitrate > 0 ? "\(model.currentBitrate)" : "", width: 36)
            Text("kbps")
            field(model.currentSampleRate > 0 ? "\(Int((model.currentSampleRate / 1000).rounded()))" : "", width: 26)
            Text("kHz")
            Spacer(minLength: 2)
            if model.currentChannels > 2 {
                Text(s.audioChannels(model.currentChannels))
            } else {
                Text(s.mono).foregroundColor(model.currentChannels == 1 ? theme.foreground : theme.shadow)
                Text(s.stereo).foregroundColor(model.currentChannels == 2 ? theme.foreground : theme.shadow)
            }
        }
        .lineLimit(1)
        .font(.custom("Arial", size: 10).weight(.bold))
        .foregroundColor(theme.foreground)
    }

    private func field(_ text: String, width: CGFloat) -> some View {
        Text(text).font(.custom("Arial", size: 10)).foregroundColor(theme.foreground)
            .frame(width: width, height: 15).background(theme.background).retroBevel(theme, sunken: true)
    }

    // MARK: Кнопки

    private var nextTrackHelp: String {
        if let next = model.nextTrack { return s.nextTrack(next.title) }
        if model.shuffleEnabled && model.repeatMode == .queue && !model.queue.isEmpty { return s.nextShuffledCycle }
        return s.endOfQueue
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button { model.previous() } label: { Image(systemName: "backward.end.fill") }
                .disabled(model.current == nil).help(s.previousTrack)
            Button {
                if model.current == nil || !model.playing { model.toggle() }
            } label: { Image(systemName: "play.fill") }
                .help(s.play)
                .disabled(model.current == nil && model.displayedTracks.isEmpty)
            Button { if model.playing { model.toggle() } } label: { Image(systemName: "pause.fill") }
                .disabled(!model.playing).help(s.pause)
            Button { model.stop() } label: { Image(systemName: "stop.fill") }
                .disabled(model.current == nil).help(s.stop)
            Button { model.next() } label: { Image(systemName: "forward.end.fill") }
                .disabled(model.current == nil).help(nextTrackHelp)
            Spacer(minLength: 0)
            Button { model.shuffleEnabled.toggle() } label: {
                Image(systemName: "shuffle")
            }
            .buttonStyle(RetroButtonStyle(theme: theme, compact: true, width: 30, isOn: model.shuffleEnabled))
            .help(s.shuffle)
            .accessibilityLabel(s.shuffle)
            .accessibilityValue(model.shuffleEnabled ? s.on : s.off)
            Button { model.cycleRepeat() } label: {
                Image(systemName: model.repeatMode == .track ? "repeat.1" : "repeat")
            }
            .buttonStyle(RetroButtonStyle(theme: theme, compact: true, width: 30, isOn: model.repeatMode != .off))
            .help("\(s.repeatLabel) — \(s.repeatModeName(model.repeatMode))")
            .accessibilityLabel(s.repeatLabel)
            .accessibilityValue(s.repeatModeName(model.repeatMode))
            // Эквалайзер у правого края; надпись синяя, когда он включён.
            Button { showEqualizer.toggle() } label: {
                Text("EQ").font(.custom("Arial", size: 11).weight(.bold))
                    .foregroundColor(model.equalizer.enabled ? theme.accent : theme.foreground)
            }
            .buttonStyle(RetroButtonStyle(theme: theme, compact: true, width: 30, isOn: showEqualizer))
            .help(s.eqHelp)
            .accessibilityLabel(s.eqHelp)
            .accessibilityValue(model.equalizer.enabled ? s.eqOn : "")
            .popover(isPresented: $showEqualizer, arrowEdge: .bottom) {
                EqualizerPanel(model: model, theme: theme) {
                    showEqualizer = false
                    DispatchQueue.main.async { managesPresets = true }
                }
            }
        }
        .font(.system(size: 10, weight: .bold))
        .buttonStyle(RetroButtonStyle(theme: theme, compact: true, width: 30))
    }
}

// MARK: - Элементы панели

/// Полоса позиции следит только за часами воспроизведения.
/// Во время перетаскивания бегунок двигается локально, а перемотка движка выполняется по отпусканию.
private struct PositionSlider: View {
    let model: PlayerModel
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let theme: PlayerTheme
    @State private var scrubbing: Double?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        RetroSlider(
            value: Binding(
                get: { scrubbing ?? clock.position },
                set: { newValue in
                    if scrubbing != nil {
                        scrubbing = newValue
                    } else {
                        model.seek(newValue)
                    }
                }
            ),
            range: 0...max(1, duration),
            theme: theme,
            onEditingChanged: { editing in
                if editing {
                    scrubbing = clock.position
                } else if let target = scrubbing {
                    scrubbing = nil
                    if enabled, model.current != nil { model.seek(target) }
                }
            },
            onEditingCancelled: { scrubbing = nil }
        )
        .onChange(of: enabled) { if !$0 { scrubbing = nil } }
    }
}

private struct TimeReadout: View {
    @ObservedObject var clock: PlaybackClock
    let loaded: Bool
    let duration: Double
    let showRemaining: Bool
    var body: some View { Text(text) }

    private var text: String {
        guard loaded else { return "00:00" }
        let seconds = showRemaining ? max(0, duration - clock.position) : clock.position
        let value = Int(seconds.isFinite ? min(max(0, seconds), 1e9) : 0)
        let sign = showRemaining ? "-" : ""
        if value >= 3600 {
            return String(format: "%@%d:%02d:%02d", sign, value / 3600, (value / 60) % 60, value % 60)
        }
        return String(format: "%@%02d:%02d", sign, value / 60, value % 60)
    }
}

/// Бегущая строка начинается с начала названия после смены трека.
private struct Marquee: View {
    let text: String
    let trackID: UUID?
    let active: Bool
    private let textWidth: CGFloat
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let font = NSFont(name: "Arial", size: 12) ?? .systemFont(ofSize: 12)

    init(text: String, trackID: UUID?, active: Bool) {
        self.text = text
        self.trackID = trackID
        self.active = active
        textWidth = (text as NSString).size(withAttributes: [.font: Self.font]).width
    }

    var body: some View {
        GeometryReader { geometry in
            let scrolls = active && !reduceMotion && textWidth + 12 > geometry.size.width
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !scrolls)) { context in
                let gap: CGFloat = 40
                let cycle = textWidth + gap
                let elapsed = max(0, context.date.timeIntervalSince(start) - 1)
                let shift = scrolls ? CGFloat(elapsed * 28).truncatingRemainder(dividingBy: cycle) : 0
                HStack(spacing: gap) {
                    label
                    if scrolls { label }
                }
                .offset(x: 6 - shift)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            }
            .clipped()
        }
        .onAppear { start = Date() }
        .onChange(of: trackID) { _ in start = Date() }
        .onChange(of: active) { _ in start = Date() }
        .onChange(of: text) { _ in start = Date() }
        .accessibilityElement().accessibilityLabel(text)
    }
    private var label: some View {
        Text(text).font(Font(Self.font)).foregroundColor(.black).lineLimit(1).fixedSize()
    }
}

/// Рисует энергию логарифмических полос и удерживаемые пики спектра.
private struct SpectrumView: View {
    let isPlaying: Bool
    let readSpectrum: () -> [SpectrumBand]
    let theme: PlayerTheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying)) { _ in
            let bands = isPlaying ? readSpectrum() : []
            Canvas { canvas, size in
                let step = size.width / CGFloat(SpectrumBand.count)
                var bars = Path()
                var peaks = Path()
                for (index, band) in bands.enumerated() {
                    let x = CGFloat(index) * step
                    let height = Double(max(0, size.height - 2))
                    let blocks = Int((height * band.level / 3).rounded(.down))
                    for block in 0..<blocks {
                        let rect = CGRect(x: x, y: size.height - 1 - CGFloat(block + 1) * 3, width: step - 2, height: 2)
                        bars.addRect(rect)
                    }
                    if band.peak > 0.02 {
                        let y = size.height - 2 - CGFloat(height * band.peak)
                        peaks.addRect(CGRect(x: x, y: y, width: step - 2, height: 1))
                    }
                }
                peaks.addRect(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1))
                canvas.fill(bars, with: .color(theme.accent))
                canvas.fill(peaks, with: .color(theme.shadow))
            }
        }
        .accessibilityHidden(true)
    }
}

extension PlayerModel {
    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .queue
        case .queue: repeatMode = .track
        case .track: repeatMode = .off
        }
    }

    func adjustVolume(by delta: Double) {
        volume = min(1, max(0, volume + delta))
    }
}
