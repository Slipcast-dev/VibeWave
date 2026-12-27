import AppKit
import SwiftUI

/// Две пары светлых/тёмных граней создают классическую объёмную рамку.
/// Рамка декоративная: она не перехватывает клики и перетаскивание файлов.
struct RetroBevel: View {
    let theme: PlayerTheme
    var sunken = false
    var body: some View {
        Canvas { canvas, size in
            let width = size.width
            let height = size.height
            guard width >= 2, height >= 2 else { return }

            var outerTopLeft = Path()
            outerTopLeft.move(to: CGPoint(x: 0.5, y: height - 0.5))
            outerTopLeft.addLine(to: CGPoint(x: 0.5, y: 0.5))
            outerTopLeft.addLine(to: CGPoint(x: width - 0.5, y: 0.5))
            canvas.stroke(outerTopLeft, with: .color(sunken ? theme.shadow : theme.highlight), lineWidth: 1)

            var outerBottomRight = Path()
            outerBottomRight.move(to: CGPoint(x: 0.5, y: height - 0.5))
            outerBottomRight.addLine(to: CGPoint(x: width - 0.5, y: height - 0.5))
            outerBottomRight.addLine(to: CGPoint(x: width - 0.5, y: 0.5))
            canvas.stroke(outerBottomRight, with: .color(sunken ? theme.highlight : theme.edge), lineWidth: 1)

            var innerTopLeft = Path()
            innerTopLeft.move(to: CGPoint(x: 1.5, y: height - 1.5))
            innerTopLeft.addLine(to: CGPoint(x: 1.5, y: 1.5))
            innerTopLeft.addLine(to: CGPoint(x: width - 1.5, y: 1.5))
            canvas.stroke(innerTopLeft, with: .color(sunken ? theme.edge : theme.panel), lineWidth: 1)

            var innerBottomRight = Path()
            innerBottomRight.move(to: CGPoint(x: 1.5, y: height - 1.5))
            innerBottomRight.addLine(to: CGPoint(x: width - 1.5, y: height - 1.5))
            innerBottomRight.addLine(to: CGPoint(x: width - 1.5, y: 1.5))
            canvas.stroke(innerBottomRight, with: .color(sunken ? theme.panel : theme.shadow), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func retroBevel(_ theme: PlayerTheme, sunken: Bool = false) -> some View {
        overlay(RetroBevel(theme: theme, sunken: sunken))
    }
}

/// Нажатая кнопка меняет направление граней и сдвигает содержимое на пиксель.
/// Состояния disabled и фокус остаются частью обычной SwiftUI Button.
struct RetroButtonStyle: ButtonStyle {
    let theme: PlayerTheme
    /// Компактная кнопка для панелей плеера и плейлиста.
    var compact = false
    /// Фиксированная ширина (кнопки транспорта одинакового размера).
    var width: CGFloat? = nil
    /// Включённый переключатель рисуется вдавленным.
    var isOn = false
    /// Кнопка нижней панели: крупнее компактной, но ниже обычной.
    var toolbar = false
    /// Поля выбора заполняют доступную ширину и обрезают длинное значение.
    var expands = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let sunken = configuration.isPressed || isOn
        configuration.label
            .font(.custom("Arial", size: compact && !toolbar ? 11 : 12))
            .lineLimit(1)
            // Текст не сжимается и не обрезается: кнопка растёт по его ширине.
            .fixedSize(horizontal: !expands, vertical: true)
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
            .foregroundColor(enabled ? theme.foreground : theme.secondary.opacity(0.6))
            .offset(x: sunken ? 1 : 0, y: sunken ? 1 : 0)
            .frame(width: width)
            .padding(.horizontal, width == nil ? (toolbar ? 10 : compact ? 7 : 10) : 0)
            .padding(.vertical, toolbar ? 5 : compact ? 4 : 7)
            .background(isOn ? Color(white: 0.85) : theme.panel)
            .retroBevel(theme, sunken: sunken)
            .contentShape(Rectangle())
    }
}

/// Прямоугольный ползунок с классическим бегунком вместо современного круглого.
/// Управляется мышью, стрелками клавиатуры и действиями доступности.
struct RetroSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    let theme: PlayerTheme
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onEditingCancelled: (() -> Void)? = nil
    var doubleTapValue: Double? = nil
    @State private var dragging = false
    @GestureState private var tracking = false
    @Environment(\.isEnabled) private var enabled

    private var fraction: Double {
        guard value.isFinite, range.upperBound > range.lowerBound else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 14)
            ZStack(alignment: .leading) {
                Rectangle().fill(theme.panel).frame(height: 5).retroBevel(theme, sunken: true)
                Rectangle().fill(theme.panel).frame(width: 14, height: 22)
                    .retroBevel(theme)
                    .overlay(Rectangle().fill(theme.shadow).frame(width: 1, height: 12))
                    .offset(x: travel * fraction)
            }
            .frame(height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: doubleTapValue == nil ? 0 : 3)
                .updating($tracking) { _, state, _ in state = true }
                .onChanged { event in
                    guard enabled else { return }
                    if !dragging {
                        dragging = true
                        onEditingChanged?(true)
                    }
                    update(from: event.location.x, travel: travel)
                }
                .onEnded { event in
                    guard enabled else { cancelDrag(); return }
                    update(from: event.location.x, travel: travel)
                    if dragging {
                        dragging = false
                        onEditingChanged?(false)
                    }
                })
            .retroSliderTaps(enabled: enabled, reset: doubleTapValue.map { resetValue in
                { value = min(range.upperBound, max(range.lowerBound, resetValue)) }
            }) { location in update(from: location.x, travel: travel) }
        }
        .frame(height: 24)
        .opacity(enabled ? 1 : 0.5)
        .focusable(enabled)
        .onChange(of: enabled) { if !$0 { cancelDrag() } }
        .onChange(of: tracking) { if !$0 { cancelDrag() } }
        .onMoveCommand { direction in
            guard enabled else { return }
            if direction == .left || direction == .down { adjust(-1) }
            if direction == .right || direction == .up { adjust(1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(LanguageSettings.shared.strings.percent(Int(fraction * 100)))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: adjust(1)
            case .decrement: adjust(-1)
            @unknown default: break
            }
        }
    }
    private func cancelDrag() {
        guard dragging else { return }
        dragging = false
        onEditingCancelled?()
    }

    private func update(from x: CGFloat, travel: CGFloat) {
        let progress = min(1, max(0, (x - 7) / travel))
        value = range.lowerBound + progress * (range.upperBound - range.lowerBound)
    }

    private func adjust(_ direction: Double) {
        let step = (range.upperBound - range.lowerBound) / 100
        value = min(range.upperBound, max(range.lowerBound, value + direction * step))
    }
}

/// Вертикальный ползунок (полосы эквалайзера): бегунок в стиле Windows 95, риска нуля,
/// двойной щелчок возвращает к нулю. Мышь, стрелки и действия доступности.
struct RetroVerticalSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 1
    let theme: PlayerTheme
    /// Значение для VoiceOver, например «+3 дБ».
    var valueText: (Double) -> String = { String(format: "%.0f", $0) }
    @Environment(\.isEnabled) private var enabled

    private var fraction: Double {
        guard value.isFinite, range.upperBound > range.lowerBound else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
    private var zero: Double { range.contains(0) ? 0 : range.lowerBound }

    var body: some View {
        GeometryReader { geometry in
            let thumb: CGFloat = 12
            let travel = max(1, geometry.size.height - thumb)
            let zeroFraction = (zero - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .top) {
                Rectangle().fill(theme.shadow).frame(width: geometry.size.width, height: 1)
                    .offset(y: thumb / 2 + travel * (1 - zeroFraction))
                Rectangle().fill(theme.panel).frame(width: 5).retroBevel(theme, sunken: true)
                    .padding(.vertical, thumb / 2 - 2)
                Rectangle().fill(theme.panel).frame(width: geometry.size.width - 2, height: thumb)
                    .retroBevel(theme)
                    .overlay(Rectangle().fill(theme.shadow).frame(width: geometry.size.width - 10, height: 1))
                    .offset(y: travel * (1 - fraction))
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3).onChanged {
                if enabled { update(from: $0.location.y, thumb: thumb, travel: travel) }
            })
            .retroSliderTaps(enabled: enabled, reset: { set(zero) }) { location in
                update(from: location.y, thumb: thumb, travel: travel)
            }
        }
        .opacity(enabled ? 1 : 0.5)
        .focusable(enabled)
        .onMoveCommand { direction in
            guard enabled else { return }
            if direction == .down || direction == .left { set(value - step) }
            if direction == .up || direction == .right { set(value + step) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(valueText(value))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: set(value + step)
            case .decrement: set(value - step)
            @unknown default: break
            }
        }
    }

    private func update(from y: CGFloat, thumb: CGFloat, travel: CGFloat) {
        let progress = 1 - min(1, max(0, (y - thumb / 2) / travel))
        set(range.lowerBound + progress * (range.upperBound - range.lowerBound))
    }

    private func set(_ newValue: Double) {
        value = min(range.upperBound, max(range.lowerBound, newValue))
    }
}

private extension View {
    /// Сброс и одиночный клик взаимоисключающие. Перетаскивание начинает менять значение сразу после сдвига.
    @ViewBuilder
    func retroSliderTaps(enabled: Bool, reset: (() -> Void)?, adjust: @escaping (CGPoint) -> Void) -> some View {
        if let reset = reset {
            simultaneousGesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded {
                guard enabled else { return }
                switch $0 {
                case .first: reset()
                case .second(let tap): adjust(tap.location)
                }
            })
        } else {
            self
        }
    }
}

/// Кнопка в общем ретро-стиле, открывающая нативное меню под собой.
/// SwiftUI Menu на macOS рисует собственную кнопку и не принимает ButtonStyle.
@MainActor
struct RetroMenuButton: View {
    enum Item {
        case action(String, checked: Bool = false, () -> Void)
        case separator
    }

    let title: String
    let items: () -> [Item]
    var showsDisclosure = false
    @StateObject private var anchor = MenuAnchor()

    var body: some View {
        Button { anchor.popUp(items()) } label: {
            HStack(spacing: 8) {
                Text(title).lineLimit(1)
                if showsDisclosure {
                    Spacer(minLength: 2)
                    Text("▾")
                }
            }
        }
        .background(MenuAnchorView(anchor: anchor))
    }
}

@MainActor
final class MenuAnchor: ObservableObject {
    weak var view: NSView?

    func popUp(_ items: [RetroMenuButton.Item]) {
        guard let view = view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case .separator: menu.addItem(.separator())
            case let .action(title, checked, handler): menu.addItem(ClosureMenuItem(title, checked: checked, handler: handler))
            }
        }
        // Верхний левый угол меню — под нижним краем кнопки.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 2 : -2), in: view)
    }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        if anchor.view !== view { anchor.view = view }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}
