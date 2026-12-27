import SwiftUI
import VibeWaveCore

@MainActor
struct GeneralSettingsView: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var preferences: SettingsPreferences
    @ObservedObject private var languages = LanguageSettings.shared

    @AppStorage("playlist.singleClickPlayback") private var singleClickPlayback = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RetroChoice(title: languages.strings.interfaceLanguage, selection: $languages.preference,
                        options: [
                            (.system, languages.strings.systemLanguageOption),
                            (.ru, AppLanguage.ru.nativeName), (.en, AppLanguage.en.nativeName)
                        ])
            Toggle(languages.strings.restoreQueueAtLaunch, isOn: $model.restorePlaybackOnLaunch)
            Text(languages.strings.restoreQueuePausedHelp)
                .font(.caption).foregroundColor(.secondary)
            Toggle(languages.strings.quitWhenPlayerCloses, isOn: $preferences.quitOnClose)
            Toggle(languages.strings.singleClickPlayback, isOn: $singleClickPlayback)
            Button(languages.strings.resetGeneralSettings) {
                languages.preference = .system
                model.restorePlaybackOnLaunch = false
                preferences.quitOnClose = false
                singleClickPlayback = true
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
struct MetadataSettingsView: View {
    @ObservedObject var preferences: SettingsPreferences
    @ObservedObject private var languages = LanguageSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(languages.strings.loadEmbeddedArtwork, isOn: $preferences.showArtwork)
            Toggle(languages.strings.confirmMetadataEdits, isOn: $preferences.confirmTagEdits)
            Button(languages.strings.resetMetadataSettings) {
                preferences.showArtwork = true
                preferences.confirmTagEdits = false
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
struct UpdateSettingsView: View {
    @ObservedObject var preferences: SettingsPreferences
    let updater: Updater?
    @ObservedObject private var languages = LanguageSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(languages.strings.checkUpdatesAtLaunch,
                   isOn: $preferences.automaticUpdates)
            if let updater = updater {
                UpdateCheckControls(updater: updater)
            } else {
                Text(languages.strings.updateUnavailableHere)
                    .foregroundColor(.secondary)
            }
            Button(languages.strings.resetUpdateSettings) {
                preferences.automaticUpdates = true
            }.disabled(preferences.automaticUpdates)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
private struct UpdateCheckControls: View {
    @ObservedObject var updater: Updater
    @ObservedObject private var languages = LanguageSettings.shared

    var body: some View {
        Text(languages.strings.installedVersion + " " + updater.currentVersion)
        HStack {
            Button(languages.strings.checkUpdatesNow) { updater.checkNow() }.disabled(updater.busy)
            if updater.status == .checking || updater.status == .downloading { ProgressView().controlSize(.small) }
        }
        if !statusText.isEmpty { Text(statusText).foregroundColor(.secondary) }
    }

    private var statusText: String {
        switch updater.status {
        case .idle: return ""
        case .checking: return languages.strings.updateStatusChecking
        case .noCompatibleUpdate: return languages.strings.updateStatusCurrent
        case .deferred: return languages.strings.updateStatusDeferred
        case .downloading: return languages.strings.updateStatusDownloading
        case .waitingForStop: return languages.strings.updateStatusWaiting
        case .failed: return languages.strings.updateStatusFailed
        }
    }
}
