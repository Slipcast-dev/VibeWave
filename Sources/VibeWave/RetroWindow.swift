import AppKit
import SwiftUI
import VibeWaveCore

/// Окно без системной полосы macOS: заголовок и кнопки рисует RetroCaptionView.
/// Возможность стать key/main нужна для клавиатуры в borderless-окне.
final class RetroWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    static let normalMinimumHeight: CGFloat = 460
    private static let compactHeight: CGFloat = 68
    private static let autosaveName = "VibeWaveMainWindow"
    private static let sidebarStep: CGFloat = 184

    private var restoredFrame: NSRect?
    private var zoomedFrame: NSRect?
    private var libraryVisible: Bool?
    private var normalHeight: CGFloat?
    private lazy var expandedMaximumSize = contentMaxSize
    var togglePlayback: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Текстовый редактор получает событие раньше окна; пробел в названии не перехватывается.
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            togglePlayback?()
        } else { super.keyDown(with: event) }
    }

    override func zoom(_ sender: Any?) {
        guard normalHeight == nil, let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        if let previous = restoredFrame, frame == zoomedFrame {
            restoredFrame = nil
            zoomedFrame = nil
            setFrame(fitted(previous, in: visible), display: true, animate: true)
        } else {
            // Ручное перемещение или изменение размера делает старую рамку восстановления недействительной.
            restoredFrame = frame
            zoomedFrame = visible
            setFrame(visible, display: true, animate: true)
        }
    }

    static func minimumWidth(libraryVisible: Bool) -> CGFloat { libraryVisible ? 660 : 480 }

    func restoreSavedFrame(libraryVisible: Bool) {
        self.libraryVisible = libraryVisible
        contentMinSize = NSSize(width: Self.minimumWidth(libraryVisible: libraryVisible), height: Self.normalMinimumHeight)
        if !setFrameUsingName(Self.autosaveName) { center() }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { center() }
        if let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            setFrame(fitted(frame, in: visible), display: false)
        }
        setFrameAutosaveName(Self.autosaveName)
    }

    func updateLayout(libraryVisible: Bool, compact: Bool, floating: Bool) {
        level = floating ? .floating : .normal
        let previouslyWide = self.libraryVisible ?? libraryVisible
        let libraryChanged = previouslyWide != libraryVisible
        let wasCompact = normalHeight != nil
        self.libraryVisible = libraryVisible
        guard libraryChanged || compact != wasCompact else { return }

        var updated = frame
        let top = updated.maxY
        if libraryChanged {
            // Сохраняем ширину области плейлиста, к ней добавляется или вычитается сайдбар.
            updated.size.width += libraryVisible ? Self.sidebarStep : -Self.sidebarStep
        }

        if compact && !wasCompact {
            normalHeight = updated.height
            saveFrame(usingName: Self.autosaveName)
            setFrameAutosaveName("")
            contentMinSize = NSSize(width: Self.minimumWidth(libraryVisible: libraryVisible), height: Self.compactHeight)
            contentMaxSize = NSSize(width: expandedMaximumSize.width, height: Self.compactHeight)
            updated.size.height = Self.compactHeight
        } else if !compact && wasCompact {
            contentMaxSize = expandedMaximumSize
            contentMinSize = NSSize(width: Self.minimumWidth(libraryVisible: libraryVisible), height: Self.normalMinimumHeight)
            updated.size.height = normalHeight ?? Self.normalMinimumHeight
            normalHeight = nil
        } else {
            contentMinSize.width = Self.minimumWidth(libraryVisible: libraryVisible)
        }
        updated.origin.y = top - updated.height
        if let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            updated = fitted(updated, in: visible)
        }
        restoredFrame = nil
        zoomedFrame = nil
        setFrame(updated, display: true, animate: isVisible)
        if !compact && wasCompact {
            saveFrame(usingName: Self.autosaveName)
            setFrameAutosaveName(Self.autosaveName)
        }
    }

    private func fitted(_ requested: NSRect, in visible: NSRect) -> NSRect {
        var fitted = requested
        fitted.size.width = min(visible.width, max(contentMinSize.width, fitted.width))
        fitted.size.height = min(visible.height, max(contentMinSize.height, fitted.height))
        fitted.origin.x = max(visible.minX, min(fitted.origin.x, visible.maxX - fitted.width))
        fitted.origin.y = max(visible.minY, min(fitted.origin.y, visible.maxY - fitted.height))
        return fitted
    }
}

/// Единственный владелец окна; SwiftUI по-прежнему владеет содержимым экрана.
final class RetroWindowController: NSWindowController {
    init(model: PlayerModel) {
        let wide = UserDefaults.standard.bool(forKey: "classic.showLibrary")
        let window = RetroWindow(contentRect: NSRect(x: 0, y: 0, width: wide ? 680 : 480, height: 640),
                                 styleMask: [.borderless, .resizable, .miniaturizable, .closable],
                                 backing: .buffered, defer: false)
        window.togglePlayback = { [weak model] in model?.toggle() }
        window.title = "VibeWave"
        window.isReleasedWhenClosed = false
        window.hasShadow = true
        window.isOpaque = true
        window.backgroundColor = NSColor.windowBackgroundColor
        super.init(window: window)
        window.restoreSavedFrame(libraryVisible: wide)
        window.contentView = NSHostingView(rootView: ContentView(model: model))
    }
    required init?(coder: NSCoder) { nil }

    func present() {
        guard let window = window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}

/// AppKit-полоска заголовка даёт настоящую область перетаскивания и рабочие
/// системные действия. Ни невидимых кнопок macOS, ни декоративных дублей здесь нет.
struct RetroWindowTitleBar: NSViewRepresentable {
    let theme: PlayerTheme
    let strings: Strings
    func makeNSView(context: Context) -> RetroCaptionView { RetroCaptionView(theme: theme, strings: strings) }
    func updateNSView(_ view: RetroCaptionView, context: Context) {
        if view.theme != theme { view.theme = theme }
        if view.strings.titleBar != strings.titleBar { view.strings = strings }
    }
}

final class RetroCaptionView: NSView {
    var theme: PlayerTheme { didSet { buttons.forEach { $0.theme = theme }; needsDisplay = true } }
    /// Подсказки и доступные имена кнопок меняются вместе с языком интерфейса.
    var strings: Strings { didSet { applyStrings() } }
    private var buttons: [RetroCaptionButton] = []
    override var isFlipped: Bool { true }

    init(theme: PlayerTheme, strings: Strings) {
        self.theme = theme
        self.strings = strings
        super.init(frame: .zero)
        for kind in [RetroCaptionButton.Kind.minimize, .maximize, .close] {
            let button = RetroCaptionButton(kind: kind, theme: theme)
            button.target = self
            button.action = #selector(performWindowAction(_:))
            addSubview(button)
            buttons.append(button)
        }
        setAccessibilityRole(.group)
        applyStrings()
    }
    required init?(coder: NSCoder) { nil }

    private func applyStrings() {
        setAccessibilityLabel(strings.titleBar)
        for button in buttons {
            switch button.kind {
            case .minimize: button.toolTip = strings.minimize
            case .maximize: button.toolTip = strings.zoom
            case .close: button.toolTip = strings.closeWindow
            }
            button.setAccessibilityLabel(button.toolTip)
        }
    }

    override func layout() {
        super.layout()
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: bounds.width - 4 - CGFloat(3 - index) * 22,
                                  y: (bounds.height - 18) / 2, width: 20, height: 18)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window = window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                center.addObserver(self, selector: #selector(updateKeyState), name: name, object: window)
            }
        }
        needsDisplay = true
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func updateKeyState() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(window?.isKeyWindow == true ? theme.titleBar : theme.shadow).setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.white
        ]
        ("♪  VibeWave" as NSString).draw(at: NSPoint(x: 7, y: (bounds.height - 15) / 2), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil) }
        else { window?.performDrag(with: event) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func performWindowAction(_ sender: RetroCaptionButton) {
        switch sender.kind {
        case .minimize: window?.miniaturize(nil)
        case .maximize: window?.zoom(nil)
        case .close: window?.close()
        }
    }
}

/// Квадратная кнопка NSButton сохраняет стандартную обработку нажатия и доступность.
final class RetroCaptionButton: NSButton {
    enum Kind { case minimize, maximize, close }
    let kind: Kind
    var theme: PlayerTheme { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    init(kind: Kind, theme: PlayerTheme) {
        self.kind = kind
        self.theme = theme
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted ?? false
        NSColor(theme.panel).setFill()
        bounds.fill()
        let top = NSColor(pressed ? theme.shadow : theme.highlight)
        let bottom = NSColor(pressed ? theme.highlight : theme.edge)
        top.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        bottom.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        NSColor(theme.foreground).setStroke()
        NSColor(theme.foreground).setFill()
        let offset: CGFloat = pressed ? 1 : 0
        let glyph = NSBezierPath()
        glyph.lineWidth = 1.5
        switch kind {
        case .minimize:
            NSRect(x: 5 + offset, y: 12 + offset, width: 8, height: 2).fill()
        case .maximize:
            glyph.appendRect(NSRect(x: 5 + offset, y: 4 + offset, width: 9, height: 9))
            glyph.move(to: NSPoint(x: 5 + offset, y: 6 + offset))
            glyph.line(to: NSPoint(x: 14 + offset, y: 6 + offset))
            glyph.stroke()
        case .close:
            glyph.move(to: NSPoint(x: 6 + offset, y: 5 + offset))
            glyph.line(to: NSPoint(x: 14 + offset, y: 13 + offset))
            glyph.move(to: NSPoint(x: 14 + offset, y: 5 + offset))
            glyph.line(to: NSPoint(x: 6 + offset, y: 13 + offset))
            glyph.stroke()
        }
    }
}
