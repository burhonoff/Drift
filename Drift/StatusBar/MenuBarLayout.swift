import AppKit
import DriftCore

/// Содержимое строки меню в готовом для рисования виде.
struct MenuBarContent: Equatable {
    var speed: (down: String, up: String)?
    var today: String?
    /// Высоты столбиков от 0 до 1.
    var sparkline: [Double]?
    /// Место под значок самого активного приложения. Картинки нет, когда сеть никто не использует.
    var icon: MenuBarIcon?

    static func == (lhs: MenuBarContent, rhs: MenuBarContent) -> Bool {
        lhs.speed?.down == rhs.speed?.down && lhs.speed?.up == rhs.speed?.up
            && lhs.today == rhs.today && lhs.sparkline == rhs.sparkline && lhs.icon == rhs.icon
    }
}

struct MenuBarIcon: Equatable {
    var image: CGImage?

    static func == (lhs: MenuBarIcon, rhs: MenuBarIcon) -> Bool { lhs.image === rhs.image }
}

/// Раскладка и рисование содержимого строки меню.
///
/// Ширина колонок считается по самым длинным возможным строкам, а числа прижаты вправо,
/// поэтому соседние значки не сдвигаются.
@MainActor
struct MenuBarLayout {
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    private static let labelFont = NSFont.systemFont(ofSize: 8, weight: .regular)
    private static let columnGap: CGFloat = 7
    private static let arrowWidth: CGFloat = 9
    private static let barWidth: CGFloat = 1
    static let iconSide: CGFloat = 16

    private let speedWidth: CGFloat
    private let todayWidth: CGFloat
    private let todayLabel: String

    init(formatter: UnitFormatter) {
        todayLabel = String(localized: "today", comment: "Подпись над трафиком за день в строке меню")
        speedWidth = Self.arrowWidth + Self.width(of: formatter.widestSpeeds, font: Self.numberFont)
        todayWidth = max(
            Self.width(of: formatter.widestSizes, font: Self.numberFont),
            Self.width(of: [todayLabel], font: Self.labelFont)
        )
    }

    /// Ширина зависит только от набора элементов, но не от чисел. `0`, если всё отключено.
    func width(of content: MenuBarContent) -> CGFloat {
        let widths = columnWidths(of: content)
        return widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * Self.columnGap
    }

    func draw(_ content: MenuBarContent, color: NSColor, height: CGFloat) {
        var x: CGFloat = 0
        func column(_ width: CGFloat, _ draw: (NSRect) -> Void) {
            draw(NSRect(x: x, y: 0, width: width, height: height))
            x += width + Self.columnGap
        }
        if let icon = content.icon {
            column(Self.iconSide) { rect in
                guard let image = icon.image, let context = NSGraphicsContext.current?.cgContext else { return }
                context.interpolationQuality = .high
                context.draw(image, in: NSRect(
                    x: rect.minX, y: ((rect.height - Self.iconSide) / 2).rounded(),
                    width: Self.iconSide, height: Self.iconSide
                ))
            }
        }
        if let bars = content.sparkline {
            column(Self.width(ofBars: bars)) { Self.drawBars(bars, color: color, in: $0) }
        }
        if let speed = content.speed {
            column(speedWidth) { rect in
                for (arrow, value, isTop) in [("↓", speed.down, true), ("↑", speed.up, false)] {
                    Self.draw(arrow, font: Self.numberFont, color: color, isTop: isTop, isLeading: true, in: rect)
                    Self.draw(value, font: Self.numberFont, color: color, isTop: isTop, in: rect)
                }
            }
        }
        if let today = content.today {
            column(todayWidth) { rect in
                let labelColor = color.withAlphaComponent(color.alphaComponent * 0.7)
                Self.draw(todayLabel, font: Self.labelFont, color: labelColor, isTop: true, in: rect)
                Self.draw(today, font: Self.numberFont, color: color, isTop: false, in: rect)
            }
        }
    }

    private func columnWidths(of content: MenuBarContent) -> [CGFloat] {
        [
            content.icon.map { _ in Self.iconSide },
            content.sparkline.map(Self.width(ofBars:)),
            content.speed.map { _ in speedWidth },
            content.today.map { _ in todayWidth },
        ].compactMap { $0 }
    }

    private static func width(ofBars bars: [Double]) -> CGFloat { CGFloat(bars.count) * barWidth }

    private static func width(of strings: [String], font: NSFont) -> CGFloat {
        strings.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
    }

    private static func draw(
        _ text: String, font: NSFont, color: NSColor, isTop: Bool, isLeading: Bool = false, in rect: NSRect
    ) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let x = isLeading ? rect.minX : rect.maxX - (text as NSString).size(withAttributes: attributes).width
        (text as NSString).draw(
            at: NSPoint(x: x, y: baseline(isTop: isTop, in: rect)), withAttributes: attributes
        )
    }

    private static func baseline(isTop: Bool, in rect: NSRect) -> CGFloat {
        let lineHeight = ceil(numberFont.ascender - numberFont.descender)
        let bottom = floor((rect.height - lineHeight * 2) / 2)
        return isTop ? bottom + lineHeight : bottom
    }

    private static func drawBars(_ bars: [Double], color: NSColor, in rect: NSRect) {
        let area = rect.insetBy(dx: 0, dy: 4)
        color.withAlphaComponent(color.alphaComponent * 0.35).setFill()
        NSRect(x: area.minX, y: area.minY, width: area.width, height: 0.5).fill()
        color.setFill()
        for (index, value) in bars.enumerated() where value > 0 {
            NSRect(
                x: area.minX + CGFloat(index) * barWidth,
                y: area.minY,
                width: barWidth,
                height: max(1, area.height * value)
            ).fill()
        }
    }
}
