import SwiftUI
import VibeWaveCore

@MainActor
struct GeneralSettingsView: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var preferences: SettingsPreferences
    @ObservedObject private var languages = LanguageSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RetroChoice(title: languages.text("Язык интерфейса", "Interface language"), selection: $languages.preference,
                        options: [
                            (.system, languages.text("Как в системе", "System")),
                            (.ru, AppLanguage.ru.nativeName), (.en, AppLanguage.en.nativeName)
                        ])
            Toggle(languages.text("Восстанавливать очередь и позицию при запуске",
                                  "Restore queue and position at launch"), isOn: $model.restorePlaybackOnLaunch)
            Text(languages.text("Трек откроется на паузе.", "The track opens paused."))
                .font(.caption).foregroundColor(.secondary)
            Toggle(languages.text("Завершать приложение при закрытии окна плеера",
                                  "Quit when the player window closes"), isOn: $preferences.quitOnClose)
            Button(languages.text("Сбросить общие настройки", "Reset general settings")) {
                languages.preference = .system
                model.restorePlaybackOnLaunch = false
                preferences.quitOnClose = false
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
            Toggle(languages.text("Загружать встроенную обложку в редакторе",
                                  "Load embedded artwork in the tag editor"), isOn: $preferences.showArtwork)
            Toggle(languages.text("Подтверждать запись тегов и обложек",
                                  "Confirm writing tags and artwork"), isOn: $preferences.confirmTagEdits)
            Button(languages.text("Сбросить настройки метаданных", "Reset metadata settings")) {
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
            Toggle(languages.text("Проверять обновления при запуске", "Check for updates at launch"),
                   isOn: $preferences.automaticUpdates)
            if let updater = updater {
                UpdateCheckControls(updater: updater)
            } else {
                Text(languages.text("В этой сборке проверка обновлений недоступна.",
                                    "Update checks are unavailable in this build."))
                    .foregroundColor(.secondary)
            }
            Button(languages.text("Сбросить настройки обновлений", "Reset update settings")) {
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
        Text(languages.text("Установленная версия", "Installed version") + " " + updater.currentVersion)
        HStack {
            Button(languages.text("Проверить сейчас", "Check Now")) { updater.checkNow() }.disabled(updater.busy)
            if updater.status == .checking || updater.status == .downloading { ProgressView().controlSize(.small) }
        }
        if !statusText.isEmpty { Text(statusText).foregroundColor(.secondary) }
    }

    private var statusText: String {
        switch updater.status {
        case .idle: return ""
        case .checking: return languages.text("Проверка обновлений…", "Checking for updates…")
        case .noCompatibleUpdate: return languages.text("Совместимых обновлений нет.", "No compatible update is available.")
        case .deferred: return languages.text("Установка отложена.", "Installation deferred.")
        case .downloading: return languages.text("Загрузка и проверка обновления…", "Downloading and verifying the update…")
        case .waitingForStop: return languages.text("Обновление установится после остановки или выхода.",
                                                    "The update will install after stopping playback or quitting.")
        case .failed: return languages.text("Не удалось проверить или установить обновление.",
                                            "Could not check for or install the update.")
        }
    }
}
