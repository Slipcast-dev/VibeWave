/// Подписи аудионастроек, включая выбор устройства Core Audio.
public struct AudioSettingsStrings: Sendable {
    public let equalizerPresets: String
    public let close: String
    public let confirmWriteGain: String
    public let write: String
    public let writeGainExplanation: String
    public let gainMode: String
    public let off: String
    public let track: String
    public let album: String
    public let preamp: String
    public let missingGain: String
    public let preventClipping: String
    public let albumAnalysisHelp: String
    public let analyzeView: String
    public let editGainTags: String
    public let transitions: String
    public let gapless: String
    public let crossfade: String
    public let secondsSuffix: String
    public let preserveAlbums: String
    public let transitionHelp: String
    public let resetSound: String
    public let outputDevice: String
    public let systemOutput: String
    public let unavailableOutput: String
    public let fallbackOutput: String
    public let outputFailure: String

    public static let ru = AudioSettingsStrings(
        equalizerPresets: "Эквалайзер и пресеты…",
        close: "Закрыть",
        confirmWriteGain: "Записать ReplayGain в файлы?",
        write: "Записать",
        writeGainExplanation: "Актуальные результаты анализа заменят поля ReplayGain в файлах MP3, FLAC, MPEG-4 Audio и Ogg.",
        gainMode: "Режим",
        off: "Выключен",
        track: "Трек",
        album: "Альбом",
        preamp: "Предусиление",
        missingGain: "Если усиление неизвестно",
        preventClipping: "Ограничивать усиление по пику",
        albumAnalysisHelp: "Для альбомного анализа откройте раздел со всеми треками альбома.",
        analyzeView: "Анализировать текущий раздел",
        editGainTags: "Записать теги ReplayGain…",
        transitions: "Переходы между треками",
        gapless: "Без пауз",
        crossfade: "Плавное сведение",
        secondsSuffix: " с",
        preserveAlbums: "Не сводить треки одного альбома",
        transitionHelp: "Переходы работают между треками с одинаковым форматом звукового потока.",
        resetSound: "Сбросить ReplayGain и переходы",
        outputDevice: "Устройство вывода",
        systemOutput: "Системный выход",
        unavailableOutput: "Устройство недоступно",
        fallbackOutput: "Пока выбранное устройство недоступно, VibeWave использует системный выход.",
        outputFailure: "Не удалось сменить устройство вывода."
    )

    public static let en = AudioSettingsStrings(
        equalizerPresets: "Equalizer and presets…",
        close: "Close",
        confirmWriteGain: "Write ReplayGain to files?",
        write: "Write",
        writeGainExplanation: "Current analysis results will replace ReplayGain fields in MP3, FLAC, MPEG-4 Audio and Ogg files.",
        gainMode: "Mode",
        off: "Off",
        track: "Track",
        album: "Album",
        preamp: "Preamp",
        missingGain: "Missing gain",
        preventClipping: "Limit gain using sample peak",
        albumAnalysisHelp: "For album analysis, open a view containing all tracks from the album.",
        analyzeView: "Analyze current view",
        editGainTags: "Write ReplayGain tags…",
        transitions: "Track transitions",
        gapless: "Gapless playback",
        crossfade: "Crossfade",
        secondsSuffix: " s",
        preserveAlbums: "Skip crossfade within an album",
        transitionHelp: "Transitions work between tracks with matching audio stream formats.",
        resetSound: "Reset ReplayGain and transitions",
        outputDevice: "Output device",
        systemOutput: "System output",
        unavailableOutput: "Device unavailable",
        fallbackOutput: "VibeWave uses the system output while the selected device is unavailable.",
        outputFailure: "Could not switch the output device."
    )
}
