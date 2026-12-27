import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VibeWaveCore

/// Окно эквалайзера в стиле Windows 95: включение, пресеты, сброс,
/// предусиление и 10 полос от 32 Гц до 16 кГц (±12 дБ).
/// Изменения применяются сразу и сохраняются моделью.
@MainActor
struct EqualizerPanel: View {
    @ObservedObject var model: PlayerModel
    let theme: PlayerTheme
    @ObservedObject private var presets: EqualizerPresetLibrary
    let onManagePresets: () -> Void
    @ObservedObject private var languages = LanguageSettings.shared
    private var s: Strings { languages.strings }
    private let range = Double(EqualizerSettings.gainRange.lowerBound)...Double(EqualizerSettings.gainRange.upperBound)

    init(model: PlayerModel, theme: PlayerTheme, onManagePresets: @escaping () -> Void) {
        self.model = model
        self.theme = theme
        self.onManagePresets = onManagePresets
        _presets = ObservedObject(wrappedValue: model.userEqualizerPresets)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(s.eqTitle).fontWeight(.bold)
                Spacer(minLength: 12)
                Button { model.equalizer.enabled.toggle() } label: { Text(s.eqOn) }
                    .buttonStyle(RetroButtonStyle(theme: theme, isOn: model.equalizer.enabled, toolbar: true))
                    .help(s.eqOnHelp)
                    .accessibilityValue(model.equalizer.enabled ? s.eqOn : "")
                presetMenu
                Button { model.equalizer = EqualizerSettings(enabled: model.equalizer.enabled) } label: { Text(s.eqReset) }
                    .help(s.eqResetHelp)
            }
            HStack(alignment: .top, spacing: 4) {
                scale
                band(title: s.eqPreamp, accessibility: s.eqPreamp, value: gainBinding { $0.preamp } set: { $0.preamp = $1 })
                Rectangle().fill(theme.shadow).frame(width: 1, height: 150).padding(.horizontal, 3)
                ForEach(EqualizerSettings.bandLabels.indices, id: \.self) { index in
                    let label = EqualizerSettings.bandLabels[index]
                    band(title: label, accessibility: s.eqBand(label),
                         value: gainBinding { $0.gains[index] } set: { $0.gains[index] = $1 })
                }
            }
            .padding(8)
            .background(theme.panel).retroBevel(theme, sunken: true)

        }
        .retroPanel()
        .foregroundColor(theme.foreground)
        .buttonStyle(RetroButtonStyle(theme: theme, toolbar: true))
        .padding(10)
        .background(theme.panel)
        .preferredColorScheme(.light)
    }

    private var presetMenu: some View {
        let current = model.equalizer.preset
        let userPreset = current == nil ? presets.presets.first {
            $0.preamp == model.equalizer.preamp && $0.gains == model.equalizer.gains
        } : nil
        let labels = s.userEqualizerPresets
        return RetroMenuButton(title: s.eqPresets) {
            var items = EqualizerPreset.allCases.map { preset in
                RetroMenuButton.Item.action(s.eqPresetName(preset), checked: current == preset) {
                    model.equalizer = EqualizerSettings(preset: preset)
                }
            }
            if !presets.presets.isEmpty {
                items.append(.separator)
                items += presets.presets.map { preset in
                    .action(preset.name, checked: userPreset?.id == preset.id) { model.equalizer = preset.settings }
                }
            }
            if current == nil && userPreset == nil { items += [.separator, .action(s.eqCustom, checked: true) {}] }
            items += [.separator, .action(labels.manage, onManagePresets)]
            return items
        }
        .help(userPreset?.name ?? current.map(s.eqPresetName) ?? s.eqCustom)
    }

    /// Шкала слева от ползунков.
    private var scale: some View {
        VStack(alignment: .trailing) {
            Text("+12")
            Spacer()
            Text("0")
            Spacer()
            Text("−12")
        }
        .font(.custom("Arial", size: 9))
        .foregroundColor(theme.secondary)
        .frame(width: 22, height: 120)
        .padding(.top, 15)
    }

    private func band(title: String, accessibility: String, value: Binding<Double>) -> some View {
        VStack(spacing: 3) {
            Text(s.eqDecibels(Float(value.wrappedValue)))
                .font(.custom("Arial", size: 9)).lineLimit(1).fixedSize()
                .frame(width: 34, height: 12)
            RetroVerticalSlider(value: value, range: range, theme: theme, valueText: { s.eqDecibels(Float($0)) })
                .frame(width: 24, height: 120)
                .help("\(accessibility): \(s.eqDecibels(Float(value.wrappedValue)))")
                .accessibilityLabel(accessibility)
            Text(title).font(.custom("Arial", size: 10).weight(.bold)).lineLimit(1).fixedSize()
        }
        .frame(width: 34)
    }

    /// Изменение полосы или предусиления сразу включает эквалайзер: результат слышен без лишнего щелчка.
    private func gainBinding(get: @escaping (EqualizerSettings) -> Float,
                             set: @escaping (inout EqualizerSettings, Float) -> Void) -> Binding<Double> {
        Binding(
            get: { Double(get(model.equalizer)) },
            set: { newValue in
                var settings = model.equalizer
                set(&settings, Float(newValue.rounded()))
                settings.enabled = true
                if settings != model.equalizer { model.equalizer = settings }
            }
        )
    }
}

/// Диалог сохраняет выбор и редактирование, пока открыт системный выбор файла.
@MainActor
struct EqualizerPresetsDialog: View {
    @Environment(\.dismiss) private var dismiss
    let model: PlayerModel
    @ObservedObject var library: EqualizerPresetLibrary
    var onClose: (() -> Void)? = nil
    @ObservedObject private var languages = LanguageSettings.shared
    @State private var selectedID: UUID?
    @State private var editing: NameEdit?
    @State private var name = ""
    @State private var removing: UserEqualizerPreset?
    @State private var busy = false
    @State private var failure: UserEqualizerPresetError?
    @FocusState private var nameFocused: Bool

    private enum NameEdit { case create, rename(UUID) }

    private var labels: UserEqualizerPresetLabels { languages.strings.userEqualizerPresets }
    private var selected: UserEqualizerPreset? {
        library.presets.first { $0.id == selectedID } ?? library.presets.first
    }

    var body: some View {
        RetroDialog(title: labels.manage) {
            controls
        }
        .frame(width: 470)
        .interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: .dismissPlayerSheet)) { _ in
            if !busy { closeDialog() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let selected = selected {
                RetroChoice(title: labels.collection,
                            selection: Binding(get: { self.selected?.id }, set: { selectedID = $0 }),
                            options: library.presets.map { (Optional($0.id), $0.name) })
                .disabled(editing != nil || removing != nil || busy)
                HStack {
                    Button(labels.apply) { model.equalizer = selected.settings }
                    Button(labels.rename) {
                        editing = .rename(selected.id)
                        name = selected.name
                        failure = nil
                    }
                    Button(labels.exportFile) { exportPreset(selected) }
                    Button(labels.remove) { removing = selected }
                }
                .disabled(editing != nil || removing != nil || busy)
            }
            HStack {
                Button(labels.saveCurrent) {
                    name = ""
                    editing = .create
                    failure = nil
                }
                Button(labels.importFile) { importPreset() }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(editing != nil || removing != nil || busy || library.loadFailed)

            if let editing = editing {
                HStack {
                    TextField(labels.name, text: $name)
                        .focused($nameFocused)
                        .onSubmit { saveName(editing) }
                    Button(labels.save) { saveName(editing) }
                    Button(labels.cancel) {
                        self.editing = nil
                        failure = nil
                    }
                }
                .onAppear { nameFocused = true }
            }

            if let removing = removing {
                Text(labels.confirmRemoval(removing.name))
                HStack {
                    Button(labels.remove) {
                        do {
                            try library.remove(removing.id)
                            self.removing = nil
                        } catch { report(error) }
                    }
                    Button(labels.cancel) { self.removing = nil }
                }
            }

            if let error = failure ?? (library.loadFailed ? .invalidLibrary : nil) {
                Text(labels.message(error)).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button(languages.strings.closeWindow) { closeDialog() }.disabled(busy)
            }
        }
    }

    private func closeDialog() {
        if let onClose = onClose { onClose() }
        else { dismiss() }
    }

    private func saveName(_ edit: NameEdit) {
        do {
            switch edit {
            case .create:
                selectedID = try library.add(name: name, settings: model.equalizer).id
            case .rename(let id):
                try library.rename(id, to: name)
            }
            editing = nil
            failure = nil
        } catch { report(error) }
    }

    private func importPreset() {
        let picker = NSOpenPanel()
        picker.title = labels.importFile
        picker.allowedContentTypes = [.json]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        busy = true
        picker.begin { response in
            guard response == .OK, let url = picker.url else { busy = false; return }
            readPreset(at: url)
        }
    }

    private func readPreset(at url: URL) {
        Task {
            defer { busy = false }
            do {
                let preset = try await Task.detached(priority: .utility) {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    let resolvedURL = url.resolvingSymlinksInPath()
                    guard try resolvedURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw UserEqualizerPresetError.invalidFile
                    }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let data = try file.read(upToCount: EqualizerPresetFile.maximumSize + 1) ?? Data()
                    return try EqualizerPresetFile.decode(data)
                }.value
                selectedID = try library.addImported(preset).id
                failure = nil
            } catch { report(error, fromFile: true) }
        }
    }

    private func exportPreset(_ preset: UserEqualizerPreset) {
        let picker = NSSavePanel()
        picker.title = labels.exportFile
        picker.allowedContentTypes = [.json]
        picker.nameFieldStringValue = "VibeWave-EQ.json"
        busy = true
        picker.begin { response in
            guard response == .OK, let url = picker.url else { busy = false; return }
            writePreset(preset, to: url)
        }
    }

    private func writePreset(_ preset: UserEqualizerPreset, to url: URL) {
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .utility) {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    try EqualizerPresetFile.encode(preset).write(to: url, options: .atomic)
                }.value
                failure = nil
            } catch { report(error, fromFile: true) }
        }
    }

    private func report(_ error: Error, fromFile: Bool = false) {
        if fromFile {
            if let presetError = error as? UserEqualizerPresetError { failure = presetError }
            else { model.error = error.localizedDescription }
        } else if let presetError = error as? UserEqualizerPresetError {
            failure = presetError
        } else {
            model.error = error.localizedDescription
        }
    }
}
