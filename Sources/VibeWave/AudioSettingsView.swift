import SwiftUI
import VibeWaveCore

@MainActor
struct AudioSettingsView: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject private var languages = LanguageSettings.shared
    @ObservedObject private var output: AudioOutputDevices
    @State private var outputError: String?
    @State private var writeSelection: [Track] = []
    @State private var confirmWrite = false
    @State private var showEqualizer = false
    @State private var showPresetManager = false

    private var text: AudioSettingsStrings { languages.strings.audioSettings }

    init(model: PlayerModel) {
        self.model = model
        output = model.engine.outputDevices
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                outputControls
                Divider()
                gainControls
                Divider()
                transitionControls
                Divider()
                Button(text.equalizerPresets) { showEqualizer = true }
            }.padding(14)
        }
        .sheet(isPresented: $showEqualizer, onDismiss: { showPresetManager = false }) {
            if showPresetManager {
                EqualizerPresetsDialog(model: model, library: model.userEqualizerPresets,
                                       onClose: { showPresetManager = false })
            } else {
                VStack {
                    EqualizerPanel(model: model, theme: .retro) { showPresetManager = true }
                    Button(text.close) { showEqualizer = false }.keyboardShortcut(.cancelAction)
                }.padding(8).retroPanel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dismissPlayerSheet)) { _ in
            if showEqualizer && !showPresetManager { showEqualizer = false }
        }
        .alert(text.confirmWriteGain, isPresented: $confirmWrite) {
            Button(languages.strings.cancel, role: .cancel) { writeSelection = [] }
            Button(text.write, role: .destructive) {
                model.writeAnalyzedGain(writeSelection)
                writeSelection = []
            }
        } message: {
            Text(text.writeGainExplanation)
        }
    }

    @ViewBuilder
    private var gainControls: some View {
        Text("ReplayGain").fontWeight(.bold)
        RetroChoice(title: text.gainMode, selection: $model.audioOptions.replayGain,
                    options: [
                        (.off, text.off), (.track, text.track),
                        (.album, text.album)
                    ])
        Group {
            RetroStepper(title: text.preamp + ": \(Int(model.audioOptions.preamp)) dB",
                    value: $model.audioOptions.preamp, range: -12...12)
            RetroStepper(title: text.missingGain + ": \(Int(model.audioOptions.missingGain)) dB",
                    value: $model.audioOptions.missingGain, range: -24...12)
            Toggle(text.preventClipping,
                   isOn: $model.audioOptions.preventClipping)
        }.disabled(model.audioOptions.replayGain == .off)
        Text(text.albumAnalysisHelp)
            .font(.caption).foregroundColor(.secondary)
        HStack {
            Button(text.analyzeView) {
                model.analyzeGain(model.gainTracks)
            }
            Button(text.editGainTags) {
                writeSelection = model.gainTracks
                confirmWrite = true
            }
        }.disabled(model.gainJob != nil || model.writingTags || model.displayedTracks.isEmpty)
        if let progress = model.gainProgress {
            HStack {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                Text("\(progress.done) / \(progress.total)").monospacedDigit()
                Button(languages.strings.cancel) { model.gainJob?.cancel() }
            }
        }
        if let report = model.gainReport { Text(report).font(.caption).textSelection(.enabled) }
    }

    @ViewBuilder
    private var transitionControls: some View {
        Text(text.transitions).fontWeight(.bold)
        Toggle(text.gapless, isOn: $model.audioOptions.gapless)
        let seconds = String(format: "%.1f", model.audioOptions.crossfade)
        RetroStepper(title: text.crossfade + ": " + seconds + text.secondsSuffix,
                value: $model.audioOptions.crossfade, range: 0.0...12.0, step: 0.5)
        Toggle(text.preserveAlbums,
               isOn: $model.audioOptions.preserveAlbums).disabled(model.audioOptions.crossfade == 0)
        Text(text.transitionHelp)
            .font(.caption).foregroundColor(.secondary)
        Button(text.resetSound) {
            model.audioOptions = AudioPlaybackOptions()
        }.disabled(model.audioOptions == AudioPlaybackOptions())
    }

    @ViewBuilder
    private var outputControls: some View {
        let preferredMissing = output.preferredUID != nil && output.id(for: output.preferredUID) == nil
        var choices: [(String?, String)] {
            [(nil, text.systemOutput)] + output.available.map { ($0.uid, $0.name) }
                + (preferredMissing ? [(output.preferredUID, text.unavailableOutput)] : [])
        }
        RetroChoice(title: text.outputDevice,
                    selection: Binding(get: { output.preferredUID }, set: { uid in
                        do {
                            try model.engine.selectOutputDevice(uid)
                            outputError = nil
                        } catch {
                            outputError = error.localizedDescription
                        }
                    }), options: choices)
        if preferredMissing || output.usingSystemFallback {
            Text(text.fallbackOutput).font(.caption).foregroundColor(.secondary)
        }
        if let outputError {
            Text(text.outputFailure + " " + outputError).font(.caption).foregroundColor(.secondary)
        }
    }
}
