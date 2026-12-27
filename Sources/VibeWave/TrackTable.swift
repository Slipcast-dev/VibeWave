import AppKit
import Carbon.HIToolbox
import SwiftUI
import VibeWaveCore

/// Идентификатор экземпляра записи в списке: копии трека могут жить в разных секциях.
struct TrackRowID: Hashable {
    let sourceID: UUID?
    let trackID: UUID
}

@MainActor
struct TrackTable: View {
    @ObservedObject var model: PlayerModel
    let theme: PlayerTheme
    @Binding var revealWhenVisible: Bool
    @State private var metadataRevision = 0
    @State private var endTargeted = false
    @State private var selection = Set<TrackRowID>()
    @State private var anchor: TrackRowID?
    @State private var cursor: TrackRowID?
    @State private var pendingReveal = false
    @FocusState private var focused: FocusTarget?
    @AppStorage("playlist.singleClickPlayback") private var singleClickPlayback = true
    @ObservedObject private var languages = LanguageSettings.shared

    init(model: PlayerModel, theme: PlayerTheme, revealWhenVisible: Binding<Bool> = .constant(false)) {
        self.model = model
        self.theme = theme
        _revealWhenVisible = revealWhenVisible
    }

    private enum FocusTarget: Hashable { case list, row(TrackRowID) }

    private struct Row: Identifiable {
        let track: Track
        let sourceID: UUID?
        let number: Int
        let section: String?
        var id: TrackRowID { TrackRowID(sourceID: sourceID, trackID: track.id) }
        var payload: TrackDragPayload { TrackDragPayload(playlistID: sourceID, trackID: track.id) }
    }

    private struct GroupedRows: Identifiable {
        let section: LibrarySection?
        let rows: [Row]
        var id: String { section?.id ?? "all-rows" }
    }

    private var library: Bool { model.isLibrarySelected }
    private var flatLibrary: Bool { library && !model.groupByPlaylists && !model.showsQueryResults }

    var body: some View {
        let groups = makeGroups()
        let rows = groups.count == 1 ? groups[0].rows : groups.flatMap(\.rows)
        let rowIDs = rows.map(\.id)
        return ScrollViewReader { proxy in
            Group {
                if model.showsQueryResults && !model.hasQueryResultsSnapshot {
                    ProgressView().controlSize(.small)
                } else if rows.isEmpty {
                    emptyState
                } else {
                    let current = currentRow(in: rows)?.id
                    let playing = model.playing
                    let activity = model.listeningActivity
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(groups) { group in
                                if let section = group.section {
                                    SectionHeader(model: model, section: section, theme: theme)
                                }
                                ForEach(group.rows) { row in
                                    rowView(row, rows: rows, current: current, playing: playing,
                                            rating: activity.rating(for: row.track.url))
                                        .id(row.id).focusable().focused($focused, equals: .row(row.id))
                                }
                            }
                            if !model.showsQueryResults { endDropZone }
                        }.padding(.vertical, 2)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background).retroBevel(theme, sunken: true)
            .focusable()
            .focused($focused, equals: .list)
            .background(TrackListKeyboard { event in
                guard focused != nil else { return false }
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard modifiers.isSubset(of: .shift) else { return false }
                switch event.keyCode {
                case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                    if let row = rows.first(where: { $0.id == cursor }) { play(row) }
                case UInt16(kVK_Delete), UInt16(kVK_ForwardDelete): removeSelected(in: rows)
                case UInt16(kVK_DownArrow): moveSelection(1, extending: modifiers.contains(.shift), rows: rows, proxy: proxy)
                case UInt16(kVK_UpArrow): moveSelection(-1, extending: modifiers.contains(.shift), rows: rows, proxy: proxy)
                default: return false
                }
                return true
            })
            .onChange(of: model.current?.id) { _ in scrollToCurrent(rows, proxy: proxy) }
            .onChange(of: model.selectedID) { _ in clearSelection() }
            .onChange(of: focused) { target in
                guard NSApp.currentEvent?.type == .keyDown,
                      case .row(let id) = target, cursor != id else { return }
                cursor = id
                anchor = id
                selection = [id]
            }
            .onReceive(model.trackPresentation.$revision) { metadataRevision = $0 }
            .onAppear {
                if revealWhenVisible {
                    revealWhenVisible = false
                    revealCurrent(rows, proxy: proxy)
                } else {
                    scrollToCurrent(rows, proxy: proxy)
                }
            }
            .onChange(of: rowIDs) { ids in
                selection.formIntersection(ids)
                if !ids.contains(where: { $0 == anchor }) { anchor = nil }
                if !ids.contains(where: { $0 == cursor }) { cursor = nil }
                if pendingReveal, scrollToCurrent(rows, proxy: proxy) { pendingReveal = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .revealPlayingTrack)) { _ in
                revealCurrent(rows, proxy: proxy)
            }
        }
    }

    private func revealCurrent(_ rows: [Row], proxy: ScrollViewProxy) {
        focused = .list
        guard !scrollToCurrent(rows, proxy: proxy), let current = model.current else { return }
        guard model.libraryEntries.contains(where: {
            $0.track.id == current.id || $0.track.url == current.url
        }) else { return }
        pendingReveal = true
        model.searchText = ""
        model.searchFilter = LibraryQuery()
        model.selectedID = nil
    }

    private func makeGroups() -> [GroupedRows] {
        if model.showsQueryResults {
            let rows: [Row] = model.hasQueryResultsSnapshot ? model.queryResults.enumerated().map { index, entry in
                Row(track: entry.track, sourceID: entry.sourceID, number: index + 1, section: nil)
            } : []
            return [GroupedRows(section: nil, rows: rows)]
        }
        if !library {
            let rows = model.visibleTracks.enumerated().map { index, track in
                Row(track: track, sourceID: model.selectedID, number: index + 1, section: nil)
            }
            return [GroupedRows(section: nil, rows: rows)]
        }
        if flatLibrary {
            let rows = model.libraryEntries.enumerated().map { index, entry in
                Row(track: entry.track, sourceID: entry.sourceID, number: index + 1, section: nil)
            }
            return [GroupedRows(section: nil, rows: rows)]
        }
        return model.librarySections.map { section in
            let rows = section.tracks.enumerated().map { index, track in
                Row(track: track, sourceID: section.sourceID, number: index + 1, section: section.id)
            }
            return GroupedRows(section: section, rows: rows)
        }
    }

    private func rowView(_ row: Row, rows: [Row], current: TrackRowID?, playing: Bool, rating: Int) -> some View {
        TrackRow(model: model, presentation: model.trackPresentation, metadataRevision: metadataRevision,
                 track: row.track, number: row.number, isCurrent: row.id == current,
                 isPlaying: playing, rating: rating,
                 sourceID: row.sourceID, dropTargetID: flatLibrary ? nil : row.sourceID,
                 libraryReorder: flatLibrary, allowReorder: !model.showsQueryResults,
                 theme: theme, selected: selection.contains(row.id), singleClickPlayback: singleClickPlayback,
                 click: { count in select(row, count: count, rows: rows) },
                 drag: {
                     let dragged = selection.contains(row.id) ? rows.filter { selection.contains($0.id) } : [row]
                     return trackProvider(dragged.map(\.payload))
                 },
                 selectedTracks: {
                     let selected = rows.filter { selection.contains($0.id) }
                     return selection.contains(row.id) ? selected.map(\.track) : [row.track]
                 },
                 removeSelection: { removeSelected(in: rows) }) { play(row) }
    }

    private func play(_ row: Row) {
        if model.showsQueryResults { model.playQuery(row.track) }
        else if library { model.playLibrary(row.track, section: row.section) }
        else { model.play(row.track, in: model.visibleTracks, playlistID: row.sourceID) }
    }

    private func select(_ row: Row, count: Int, rows: [Row]) {
        focused = .list
        cursor = row.id
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        if modifiers.contains(.shift) {
            selectRange(to: row.id, in: rows, adding: modifiers.contains(.command))
        } else if modifiers.contains(.command) {
            if !selection.insert(row.id).inserted { selection.remove(row.id) }
            anchor = row.id
        } else {
            selection = [row.id]
            anchor = row.id
            if count > 1 || singleClickPlayback { play(row) }
        }
    }

    private func selectRange(to id: TrackRowID, in rows: [Row], adding: Bool = false) {
        guard let end = rows.firstIndex(where: { $0.id == id }) else { return }
        let start = rows.firstIndex(where: { $0.id == anchor }) ?? end
        if anchor == nil { anchor = rows[start].id }
        let range = Set(rows[min(start, end)...max(start, end)].map(\.id))
        selection = adding ? selection.union(range) : range
    }

    private func moveSelection(_ offset: Int, extending: Bool, rows: [Row], proxy: ScrollViewProxy) {
        guard !rows.isEmpty else { return }
        let previous = rows.firstIndex { $0.id == cursor }
        let next = previous.map { max(0, min(rows.count - 1, $0 + offset)) } ?? (offset > 0 ? 0 : rows.count - 1)
        let id = rows[next].id
        if extending {
            if anchor == nil, let previous { anchor = rows[previous].id }
            selectRange(to: id, in: rows)
        } else {
            anchor = id
            selection = [id]
        }
        cursor = id
        focused = .list
        proxy.scrollTo(id)
    }

    @discardableResult
    private func scrollToCurrent(_ rows: [Row], proxy: ScrollViewProxy) -> Bool {
        guard let row = currentRow(in: rows) else { return false }
        proxy.scrollTo(row.id, anchor: .center)
        return true
    }

    private func currentRow(in rows: [Row]) -> Row? {
        guard let current = model.current else { return nil }
        let preferred: Row?
        switch model.playbackSource {
        case .container(let sourceID):
            preferred = rows.first { $0.track.id == current.id && $0.sourceID == sourceID }
        case .library:
            preferred = rows.first { $0.track.id == current.id && $0.section == model.librarySectionStart }
        case .snapshot:
            preferred = nil
        }
        return preferred ?? rows.first { $0.track.id == current.id } ?? rows.first { $0.track.url == current.url }
    }

    private func removeSelected(in rows: [Row]) {
        model.removeTracks(rows.filter { selection.contains($0.id) }.map(\.payload))
        clearSelection()
    }

    private func clearSelection() {
        selection.removeAll()
        anchor = nil
        cursor = nil
    }

    private var endDropZone: some View {
        Color.clear.frame(height: 32).contentShape(Rectangle())
            .background(endTargeted ? theme.selection.opacity(0.18) : .clear)
            .overlay(alignment: .top) {
                if endTargeted { Rectangle().fill(theme.accent).frame(height: 2).allowsHitTesting(false) }
            }
            .onDrop(of: TrackDropDelegate.types, delegate: TrackDropDelegate(model: model,
                playlistID: library ? nil : model.selectedID, libraryReorder: flatLibrary, targeted: $endTargeted))
    }

    @ViewBuilder private var emptyState: some View {
        let s = languages.strings
        if model.showsQueryResults {
            Text(s.noQueryResults).foregroundColor(theme.secondary)
        } else {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "music.note").font(.system(size: 24)).foregroundColor(theme.secondary)
                Text(model.selected != nil ? s.emptyPlaylist : model.selectedFolder != nil ? s.emptyFolder : s.emptyLibrary)
                    .fontWeight(.bold)
                Text(s.emptyHint).foregroundColor(theme.secondary).multilineTextAlignment(.center)
                Spacer()
            }.padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// В macOS 13 нет SwiftUI onKeyPress. Монитор пропускает ввод в другие окна и текстовые поля.
private struct TrackListKeyboard: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    final class KeyView: NSView {
        var monitor: Any?
        var handle: ((NSEvent) -> Bool)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window === event.window, window.isKeyWindow,
                      !(window.firstResponder is NSTextView), self.handle?(event) == true else { return event }
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
}

/// Заголовок раздела в режиме «По плейлистам»; в него можно бросить трек (кроме папок).
@MainActor
private struct SectionHeader: View {
    let model: PlayerModel
    let section: LibrarySection
    let theme: PlayerTheme
    @State private var targeted = false
    private var icon: String {
        switch section.kind {
        case .playlist: return "music.note.list"
        case .folder: return "folder"
        case .loose: return "tray"
        }
    }
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
            Text(section.title).fontWeight(.bold).lineLimit(1)
            Text("(\(section.tracks.count))").foregroundColor(theme.secondary)
            Spacer(minLength: 0)
        }
        .font(.custom("Arial", size: 12))
        .foregroundColor(theme.foreground)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.panel).retroBevel(theme)
        .overlay(Rectangle().stroke(targeted ? theme.accent : .clear, lineWidth: 2).allowsHitTesting(false))
        .onDrop(of: section.kind == .folder ? [] : TrackDropDelegate.types,
                delegate: TrackDropDelegate(model: model, playlistID: section.sourceID, targeted: $targeted))
    }
}
