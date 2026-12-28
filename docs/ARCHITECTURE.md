# Архитектура VibeWave

## Технологии и границы ответственности

- **Swift 5.8+, SwiftUI:** панель плеера, список треков, библиотека, объёмные кнопки и ползунки.
- **AppKit:** жизненный цикл приложения, собственное окно без стандартной полосы macOS, системные меню, файловые диалоги, иконка и область перемещения окна.
- **AVFoundation / AVAudioEngine / AudioToolbox:** декодирование локальных аудиоформатов (`AVAudioFile`; Ogg — собственный разбор и `AudioConverter`), воспроизведение через `AVAudioPlayerNode`, 10-полосный эквалайзер `AVAudioUnitEQ`, баланс и громкость. Core Audio выбирает устройство вывода, Accelerate рассчитывает FFT.
- **Foundation / Codable:** JSON-библиотека, поиск файлов в папках, закладки файлов и атомарная запись.
- **URLSession, CryptoKit:** автообновление — `update.json` и архив с GitHub по HTTPS, проверка SHA-256 и подписи Ed25519.
- Сторонних пакетов нет. Других сетевых запросов, кроме автообновления, нет.

## Модули и файлы

```text
Sources/VibeWaveCore/
  AudioFormats.swift         реестр поддерживаемых аудиоформатов и UTType
  AudioMetadata.swift        атомарная запись тегов MP3/FLAC/MPEG-4/Ogg
  AudioPCMSource.swift       интерфейс порционного чтения PCM и перемотки, выбор декодера по формату
  AudioPlaybackOptions.swift настройки ReplayGain, бесшовности, сведения и расчёт усиления
  Equalizer.swift            настройки эквалайзера, частоты полос, встроенные пресеты
  FLACTag.swift              разбор и запись метаданных и обложек FLAC
  Library.swift              модели, хранилище, резервное копирование, ручной порядок, форматирование времени
  LibraryQuery.swift         поиск, фильтры, сортировка, умные списки
  ListeningActivity.swift    оценки 0–5, история прослушиваний и сессия учёта
  Localization.swift         языки интерфейса, выбор по системе, строки RU/EN
  LoudnessAnalyzer.swift     потоковый расчёт громкости BS.1770 / ReplayGain
  MP3Tag.swift               разбор ID3v1/ID3v2 и запись ID3v2
  MPEG4Metadata.swift        чтение и запись тегов и обложек MPEG-4 Audio (M4A/M4B/M4R)
  MusicFiles.swift           поиск поддерживаемых аудиофайлов в папке (только обычные файлы)
  OggAudioSource.swift       декодер Ogg Opus/Vorbis: AudioConverter, привязка к гранулам, перемотка
  OggContainer.swift         страницы Ogg, потоковый CRC, сборка пакетов, заголовки Opus/Vorbis
  OggTag.swift               чтение и запись тегов Ogg, обложки, R128 и ReplayGain
  PlaylistFile.swift         чтение и экспорт M3U, M3U8 и PLS
  ReplayGain.swift           модель и разбор тегов ReplayGain
  SpectrumAnalyzer.swift     FFT на Accelerate и 19 логарифмических полос
  ShuffleOrder.swift         случайный порядок с историей назад/вперёд и ограничением размера
  Update.swift               версии, описание обновления update.json, подпись Ed25519
  UserEqualizerPreset.swift  пользовательские пресеты эквалайзера и JSON-перенос
  VorbisComment.swift        общий разбор Vorbis Comment для FLAC и Ogg
Sources/VibeWave/
  VibeWaveApp.swift          точка входа, делегат приложения, меню, окно настроек
  RetroWindow.swift          borderless-окно, заголовок и его кнопки
  PlayerModel.swift          состояние модели, загрузка/сохранение, кэшированные производные списки
  PlayerModel+Library.swift  плейлисты, папки, перестановка и перенос треков
  PlayerModel+Import.swift   добавление файлов и папок, прогресс, отмена
  PlayerModel+Playback.swift очередь воспроизведения, управление AudioEngine, сессия
  PlayerModel+Search.swift   фоновая индексация тегов, поиск и умные списки
  PlayerModel+Listening.swift оценки и история прослушиваний
  AudioDecoding.swift        открытие источников и локализация ошибок декодирования
  AudioEngine.swift          AVAudioEngine: плеер, ReplayGain, эквалайзер, баланс, уровни, перемотка
  AudioTransitionStream.swift бесшовное воспроизведение и сведение на выделенной очереди декодирования
  PlaybackClock.swift        позиция воспроизведения отдельно от PlayerModel (тики не перерисовывают список)
  PlaybackSession.swift      сохранение и восстановление очереди и позиции на паузе
  EqualizerPanel.swift       панель эквалайзера и управление пользовательскими пресетами
  EqualizerPresetLibrary.swift хранение пользовательских пресетов в UserDefaults
  ReplayGainAnalysis.swift   фоновый анализ громкости, кэш и запись тегов
  TagEditing.swift           доступ к файлам, импорт обложек и пакетная запись тегов
  TagEditorView.swift        окно просмотра и редактирования тегов
  PlaylistExchange.swift     импорт и экспорт M3U/M3U8/PLS
  QueryEditor.swift          редактор фильтров и умных списков
  GlobalShortcuts.swift      глобальные сочетания клавиш (Carbon)
  MediaKeyControls.swift     системные медиаклавиши и Now Playing (MediaPlayer)
  SettingsPreferences.swift  общие настройки приложения
  ApplicationSettingsViews.swift вкладки настроек «Общие», «Метаданные», «Обновления»
  AudioSettingsView.swift    вкладка настроек «Звук» (ReplayGain, сведение, форматы)
  PlaybackSettingsView.swift окно «Настройки» и вкладки воспроизведения/библиотеки
  ShortcutSettingsView.swift вкладка настроек «Горячие клавиши»
  Updater.swift              автообновление: проверка, вопрос, загрузка, момент установки
  UpdateInstaller.swift      проверка архива и приложения в изолированном каталоге, процесс замены
  FolderMonitor.swift        FSEvents и очередь пересканирований
  AudioSpectrum.swift        кольцо PCM и огибающая пиков
  AudioOutputDevices.swift   выходы Core Audio и сохранённый UID
  TrackPresentation.swift    фоновые теги, подписи и миниатюра
  MediaScanner.swift         фоновое чтение файлов и папок, ImportJob, ImportProgress
  PersistenceQueue.swift     фоновая последовательная запись library.json и listening.json
  DiagnosticsRecorder.swift  локальные отчёты MetricKit о падениях и зависаниях
  LanguageSettings.swift     текущий язык, сохранение выбора, смена языка системы
  ContentView.swift          окно: панель плеера, плейлист, библиотека, нижняя панель
  ClassicPlayer.swift        табло, бегущая строка, спектроанализатор, кнопки и ползунки
  TrackTable.swift           список треков: раздел, «Общий список», «По плейлистам»
  TrackRow.swift             строка трека, контекстное меню, пункт боковой панели
  TrackDropDelegate.swift    drag and drop файлов Finder и строк приложения
  RetroControls.swift        рамки (Canvas), кнопки и ползунки в стиле Windows 95
  RetroDialog.swift          общие элементы диалогов Windows 95
  Theme.swift                палитра
```

### VibeWaveCore

Ядро не зависит от SwiftUI и AppKit. Анализ громкости декодирует PCM через AVFoundation.

- `Track` ссылается на исходный файл: URL, необязательная security-scoped закладка, название из имени файла и длительность.
- `Playlist` — ручной плейлист: идентификатор, имя, порядок треков.
- `MusicFolder` — папка на диске со списком найденных треков. `merge(files:added:)` сохраняет ID и порядок известных файлов, убирает исчезнувшие и добавляет новые в конец; известные файлы не нужно открывать повторно.
- `LibrarySnapshot` — то, что хранится на диске: плейлисты, папки и ручной порядок раздела «Вся музыка». Отсутствующие `folders` и `order` читаются как пустые.
- `LibraryStore` читает и атомарно записывает JSON. Старый формат (массив плейлистов) читается без изменения файла.
- `ManualOrder` — ручной порядок общего списка: известные ID по порядку, новые в конце.
- `MusicFiles.collect(in:isCancelled:)` рекурсивно ищет поддерживаемые аудиофайлы. Берутся только обычные файлы и символические ссылки на обычные файлы; скрытые файлы, каталоги с «музыкальным» расширением и содержимое пакетов (`.app` и т. п.) пропускаются. `nil` означает недоступную папку, отмена — `CancellationError`.
- `TrackDragPayload` — содержимое внутреннего переноса: ID источника и трека.
- `AppLanguage`, `LanguagePreference`, `Strings` — локализация (см. ниже).

Значимые типы ядра объявлены `Sendable`: их безопасно передавать из фоновых потоков.

### PlayerModel

Файлы библиотеки и истории записываются через `PersistenceQueue`: снимок собирается на главном потоке, кодирование и запись идут в фоне, запись откладывается на 0,5 с, и серия изменений одного файла сливается в одну запись. `flush()` сразу выполняет отложенные записи; он вызывается перед чтением в `init` и при выходе. После успешного чтения `library.json` копируется в `library.json.bak`; повреждённый JSON (`DecodingError`) переносится в `library.damaged-<дата>.json`, и библиотека восстанавливается из копии. Ошибки доступа к диску файл не трогают, запись тогда отключается до перезапуска.

Позиция воспроизведения (`PlaybackClock`) обновляется таймером 4 раза в секунду и наблюдается только табло, полосой позиции и Now Playing. Остальные представления следят за `PlayerModel`, где `libraryEntries` кэшируется до изменения плейлистов, папок, открытых треков или ручного порядка.

Один экземпляр принадлежит делегату приложения; SwiftUI наблюдает за его `@Published`-состоянием. Класс помечен `@MainActor`: компилятор проверяет, что состояние меняется только на главном потоке. Фоновая работа вынесена в `MediaScanner`, а результаты возвращаются через `DispatchQueue.main`.

Модель разделена на расширения по файлам:

| Файл | Ответственность |
|---|---|
| `PlayerModel.swift` | Хранимое состояние, загрузка и миграция библиотеки, `save()`, выбор раздела, `libraryEntries`, `librarySections`, `tracks(in:)` |
| `PlayerModel+Library.swift` | Создание, переименование и удаление плейлистов; удаление папок и треков; `moveTrack`, `moveTrackBy`, `moveInLibrary` |
| `PlayerModel+Import.swift` | Диалоги, открытие из Finder/Dock, `receiveFiles`, `importURLs`, `addFolders`, `rescanFolder`, `cancelImport` |
| `PlayerModel+Playback.swift` | `play`, `playLibrary`, `toggle`, `seek`, `next`, `previous`, `stop`, обновление очереди и закладок |

Основные правила:

- `selectedID == nil` — раздел «Вся музыка»; иначе выбран плейлист или папка.
- `openTracks` — музыка вне плейлистов. Она живёт только в памяти и не сохраняется.
- `current`, `queue`, `playbackSource` и `librarySectionStart` описывают воспроизведение отдельно от просматриваемого раздела.
- `playbackSource` — `.container(id)` (плейлист, папка или `nil` для очереди) либо `.library` («Вся музыка» в текущем виде).
- `createPlaylist` вызывается только явной командой пользователя.
- Изменения состава и порядка вызывают `refreshPlaybackQueue()`: следующий трек меняется. Если переходы включены, расписание перестраивается от текущей позиции.

### AudioEngine

Тракт воспроизведения через `AVAudioEngine`

```text
Файл или очередь PCM → AVAudioPlayerNode → усиление ReplayGain → EQ → баланс и громкость → выход
```

- `load(_:)` открывает источник через `AudioDecoding.open` → `AudioPCMSources.open` и подключает узлы в его формате обработки. `AVAudioFile` планируется целиком через `scheduleSegment`. Остальные источники (`OggAudioSource`) подаются очередью буферов `AudioSourceFeeder` на той же очереди декодирования, что и переходы. Битрейт считается по размеру файла.
- `AudioPCMSource` повторяет контракт `AVAudioFile`: Float32 без чередования, длина и позиция в кадрах, `read(into:frameCount:)`. Через него работают проверка импорта (`MediaScanner`), переходы (`AudioTransitionStream`) и анализ громкости (`LoudnessAnalyzer`). Источник не потокобезопасен: подача и переходы читают его только на `decodeQueue`.
- `OggAudioSource` привязывает декодированный PCM к гранулам страниц. Первая гранула прогона после сброса задаёт позицию назад от конца страницы, дальше счёт непрерывен, последняя гранула обрезает конец. Так компенсируются pre-skip Opus, собственная задержка системного декодера (у Opus он срезает 120 кадров в начале) и то, что декодер Vorbis выдаёт для первого пакета пустое окно. Системному декодеру Vorbis нужна длительность каждого пакета: её даёт `VorbisBlocks`, который читает режимы блоков с конца setup-заголовка.
- Перемотка пересоздаёт расписание с нужного кадра. `AudioTransitionStream` на последовательной очереди заранее декодирует небольшие буферы. При сведении он применяет поправку ReplayGain отдельно к каждому источнику перед смешиванием, узел ReplayGain в графе при этом обходится.
- Модель получает переход после проигрывания граничного буфера. Позиция нового трека начинается с числа уже проигранных в перекрытии кадров.
- Завершение сегмента приходит из потока звука и переносится на главный поток. Счётчик `generation` отбрасывает завершения отменённых расписаний (стоп, перемотка, смена трека). Модель получает естественный конец через `onFinish`.
- Эквалайзер: полосы `parametric` шириной в октаву на частотах `EqualizerSettings.frequencies`; `bypass` — выключатель, `globalGain` — предусиление. Изменения применяются к играющему звуку.
- Баланс и громкость — `pan` и `volume` промежуточного микшера на входе основного.
- Аудиоотвод промежуточного микшера копирует PCM в выделенное кольцо. Интерфейс читает окно отсчётов и вычисляет FFT, сглаживание и пики. При недоступности выбранного UID граф использует системный выход.
- При `AVAudioEngineConfigurationChange` движок перестраивает граф и использует последнюю известную позицию. Если восстановление не удалось, модель получает `onFailure`.

### Эквалайзер

`EqualizerSettings` (ядро) — включение, предусиление и 10 значений полос. Значения всегда приводятся к ±12 дБ и ровно к 10 полосам, в том числе при чтении сохранённых настроек. `EqualizerPreset` — 9 пресетов; `preset` определяет, совпадают ли текущие значения с пресетом.

`PlayerModel.equalizer` передаёт настройки в `AudioEngine` и сохраняет их в `UserDefaults` под ключом `equalizer`. `EqualizerPanel` показывается в popover кнопки EQ: изменение ползунка округляется до 1 дБ и включает эквалайзер.

### Импорт, прогресс и отмена

Одновременно выполняется одна задача (`importing == true`). Назначение (очередь или плейлист) фиксируется до начала работы.

1. Модель создаёт `ImportJob` и публикует `ImportProgress` (название, готово, всего).
2. `MediaScanner` в фоне ищет файлы (`MusicFiles`), затем открывает их параллельно через `DispatchQueue.concurrentPerform`. Порядок результата совпадает с порядком файлов.
3. Отчёты о прогрессе прореживаются до 10 в секунду и передаются на главный поток.
4. Готовый результат применяется на главном потоке, только если задача не отменена и не заменена новой.

Одна задача смешанного импорта читает аудио, каталоги и файлы плейлистов. FSEvents объединяет изменения и ставит папку на пересканирование. Известные файлы сохраняют порядок и UUID.

`cancelImport()` помечает задачу отменённой и сразу разблокирует интерфейс. Фоновые потоки останавливаются на ближайшем файле, их результат отбрасывается, библиотека не меняется. В нижней панели во время импорта вместо счётчика треков показываются ход работы и кнопка «Отмена».

Ошибка создания security-scoped закладки не блокирует импорт: в локальной сборке без App Sandbox app-scope key может отсутствовать. Тогда сохраняется обычный файловый URL. Файл, перемещённый без доступной закладки, потребуется добавить заново.

### Локализация

Интерфейс поддерживает русский и английский. Переключение происходит без перезапуска, поэтому строки хранятся не в `.lproj`, а в коде ядра:

- `Strings` — структура со всеми строками интерфейса; `Strings.ru` и `Strings.en` — полные экземпляры. Пропущенный перевод не скомпилируется. Строки с подстановкой — замыкания (`progressCount`, `errorCouldNotOpen` и т. п.).
- `AppLanguage.preferred(from:)` берёт первый русский или английский язык из `Locale.preferredLanguages`; если их нет, выбирается английский.
- `LanguagePreference` — выбор пользователя: `system`, `ru` или `en`.
- `LanguageSettings` (приложение, `@MainActor`) хранит выбор в `UserDefaults` под ключом `app.language`, следит за `NSLocale.currentLocaleDidChangeNotification` и публикует изменения.

Представления подписаны на `LanguageSettings.shared` и берут строки из `strings`. Модель формирует сообщения через `PlayerModel.strings` в момент ошибки. Ход импорта хранит вид операции (`ImportProgress.Kind`), а подпись строится при отрисовке, поэтому меняется вместе с языком. Главное меню приложения перестраивается при каждом изменении, подсказки кнопок заголовка обновляются через `RetroCaptionView.strings`.

В `Info.plist` указаны `CFBundleLocalizations` (ru, en) и `CFBundleAllowMixedLocalizations`: системные диалоги (выбор файлов) следуют языку macOS.

### Автообновление

- `UpdateManifest`, `AppVersion`, `UpdateSignature` (ядро): описание обновления, сравнение версий, SHA-256 и Ed25519 через CryptoKit. `isOffered` пропускает только более новую версию для подходящей macOS по HTTPS.
- `Updater` (`@MainActor`): создаётся делегатом приложения, только если `Info.plist` содержит `VWUpdateFeedURL` и `VWUpdatePublicKey`, а приложение лежит в записываемом месте (не из образа диска и не в App Translocation). Через 2 с после запуска читает `update.json`, при новой версии показывает `NSAlert` «Обновить / Позже», скачивает архив через `URLSession` и в фоне передаёт его `UpdateInstaller.prepare`.
- Момент установки: при `model.current == nil` сразу; иначе подписка на `model.$current` ждёт остановки; `applicationWillTerminate` ставит подготовленное обновление без перезапуска.
- `UpdateInstaller.prepare`: подпись описания и архива, ограничение размера, SHA-256 → изоляция проверенного архива (`0700`) → `ditto -x -k` → идентификатор и версия в `Info.plist` → `codesign --verify --strict`.
- `UpdateInstaller.launchInstaller`: передаёт сценарий через `sh -c` (без записи файла во временную папку) с фиксированным `PATH`, ждёт завершения процесса VibeWave, при работе от `root` сначала переводит `.vibewave-incoming` в `root:admin` (`go-w`), затем повторно проверяет подпись кода и SHA-256 исполняемого файла, и только после этого заменяет приложение переименованием с откатом при ошибке. Без прав на запись шаг `swap` выполняется через `osascript … with administrator privileges`.
- Выпуск: `package-release.sh` собирает `scripts/tools/UpdateSigner.swift` вместе с ядром, проверяет, что ключ соответствует `VWUpdatePublicKey` в собранном приложении, и создаёт подписанный `update.json` для выпусков с автообновлением. Переходная 4.2.0 устанавливается вручную. Ответ HTTP 404 от ленты манифеста означает отсутствие совместимого обновления.

### Drag and drop

`TrackDropDelegate` передаёт providers в `DropReceiver`. Внутренний перенос определяется по **точному** идентификатору `local.vibewave.track` в `registeredTypeIdentifiers`. Внешние файлы загружаются как `public.file-url`; порядок результатов сохраняется независимо от времени загрузки (`DispatchGroup` и защищённый `NSLock` буфер).

- Внутри одного раздела меняется порядок.
- Между сохранёнными плейлистами запись переносится.
- Из очереди и из папки трек копируется; исходная запись остаётся.
- В папку извне ничего не переносится.
- Конфликт дублей не удаляет исходную запись.
- Перетаскивание папки из Finder добавляет её в раздел «Папки».

### Окно и интерфейс

`VibeWaveApp.swift` запускает NSApplication, меню и единственный `RetroWindowController`. `RetroWindow.swift` ограничивает AppKit-часть рамкой и заголовком, а содержимое размещает в NSHostingView.

`RetroWindow` — borderless-окно с изменяемым размером, способное стать key/main. Пробел вне текстового поля переключает воспроизведение. Заголовок содержит настоящие NSButton с доступными именами и действиями сворачивания, разворачивания и закрытия. Перемещение передаётся Window Server через `performDrag(with:)`. Положение и размер сохраняются механизмом frame autosave.

`ContentView` собирает окно: заголовок, `ClassicPlayerPanel` (табло, бегущая строка, kbps/kHz, моно/стерео, спектроанализатор, громкость, баланс, позиция, кнопки ⏮ ▶ ❚❚ ■ ⏭), плейлист и при необходимости боковую панель библиотеки. `WindowSizer` расширяет окно при открытии библиотеки и сужает при закрытии. `TrackTable` показывает выбранный плейлист или папку, «Общий список» или «По плейлистам». `TrackRow` загружает подпись по тегам и передаёт жесты таблице. TrackTable хранит выделение по паре «раздел, трек» и управляет фокусом и прокруткой. Системные файловые диалоги и контекстные меню остаются нативными.

## Сборка и проверки

`VERSION` — единственный источник версии. `Resources/Info.plist` — шаблон; скрипт подставляет версию и копирует ресурсы в новый временный bundle. После подписи и проверки новая сборка заменяет старую.

`scripts/build-app.sh` собирает через SwiftPM, а без PlatformPath — напрямую через `swiftc`. `scripts/check.sh` компилирует все исходники приложения, кроме точки входа, вместе с `Checks/RegressionChecks.swift`. Списки файлов берутся по маске, поэтому новые исходники попадают в обе сборки автоматически.

CI (`.github/workflows/ci.yml`) на `macos-15-intel` выполняет `swift test`, сборку `.app`, проверку подписи и `scripts/check.sh`.

`dist/` и `.build/` — производные артефакты, они не входят в Git. Исходные изображения и аудиофикстуры входят в репозиторий: они нужны для воспроизводимой сборки и проверок.

## Документация API

- [NSWindow.performDrag](https://developer.apple.com/documentation/appkit/nswindow/performdrag(with:))
- [Сохранение положения окна](https://developer.apple.com/documentation/appkit/nswindow/setframeautosavename(_:))
- [AVAudioEngine](https://developer.apple.com/documentation/avfaudio/avaudioengine)
- [AVAudioUnitEQ](https://developer.apple.com/documentation/avfaudio/avaudiouniteq)
- [FileManager.enumerator](https://developer.apple.com/documentation/foundation/filemanager/enumerator(at:includingpropertiesforkeys:options:errorhandler:))
- [DispatchQueue.concurrentPerform](https://developer.apple.com/documentation/dispatch/dispatchqueue/concurrentperform(iterations:execute:))
- [SwiftUI drag and drop](https://developer.apple.com/documentation/swiftui/drag-and-drop)
