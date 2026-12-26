import AppKit
import DriftCore
import SwiftUI

/// Элемент строки меню и всплывающее окно.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    /// Ниже этой скорости (байт/с) график не растягивается на всю высоту,
    /// иначе фоновый шум выглядел бы как активная загрузка.
    private static let sparklineFloor = 200_000.0
    /// Ступени высоты столбиков. Совпадает с точностью рисования и убирает лишние перерисовки.
    private static let sparklineSteps = 28.0

    private static let horizontalPadding: CGFloat = 4

    private let model: AppModel
    private let openProcesses: () -> Void
    private let openSettings: () -> Void
    private var formatter: UnitFormatter
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let view: MenuBarView
    private var shown: MenuBarContent?
    private var shownWidth: CGFloat?
    private var hasStaleCopies = false
    private var ticksSinceCopies = 0

    init(model: AppModel, openProcesses: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.model = model
        self.openProcesses = openProcesses
        self.openSettings = openSettings
        formatter = model.formatter
        view = MenuBarView(layout: MenuBarLayout(formatter: formatter))
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.imagePosition = .imageOnly
        item.button?.addSubview(view)
        refresh()
    }

    /// Вызывается раз в секунду.
    func refresh() {
        if model.formatter != formatter {
            formatter = model.formatter
            view.layout = MenuBarLayout(formatter: formatter)
        }
        let content = makeContent()
        if content != shown {
            shown = content
            show(content)
        }
        refreshCopiesIfNeeded()
    }

    private func show(_ content: MenuBarContent) {
        let width = view.contentWidth(of: content)
        if width != shownWidth {
            shownWidth = width
            resize(to: width)
        }
        view.show(content)
        hasStaleCopies = true
    }

    /// Любое присваивание свойств кнопки, даже прежнего значения, вызывает перерисовку всех копий.
    /// Поэтому трогаем её, только когда изменился набор элементов.
    private func resize(to width: CGFloat) {
        guard let button = item.button else { return }
        let isEmpty = width == 0
        // Все элементы отключены: значок остаётся, иначе до настроек было бы не добраться.
        button.image = isEmpty
            ? NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil) : nil
        item.length = isEmpty ? NSStatusItem.squareLength : width + Self.horizontalPadding * 2
        view.isHidden = isEmpty
        view.frame = NSRect(x: Self.horizontalPadding, y: 0, width: width, height: button.bounds.height)
        view.autoresizingMask = .height
    }

    /// Система держит копию значка для каждого экрана и рабочего стола. Их перерисовка стоит
    /// в 10 раз дороже самого обновления, поэтому копии обновляем реже, чем активный экран.
    private func refreshCopiesIfNeeded() {
        ticksSinceCopies += 1
        let interval = NSScreen.screens.count > 1 ? 5 : 10
        guard hasStaleCopies, ticksSinceCopies >= interval else { return }
        ticksSinceCopies = 0
        hasStaleCopies = false
        item.button?.setAccessibilityLabel(accessibilityLabel)
        item.button?.needsDisplay = true
    }

    private func makeContent() -> MenuBarContent {
        let options = model.settings
        let snapshot = model.snapshot
        return MenuBarContent(
            speed: options.showsSpeed
                ? (formatter.speed(snapshot.speed.down), formatter.speed(snapshot.speed.up)) : nil,
            today: options.showsToday ? formatter.size(snapshot.today.total) : nil,
            sparkline: options.showsSparkline ? sparkline : nil,
            icon: options.showsActiveApp ? MenuBarIcon(image: snapshot.active.first.flatMap {
                AppIcons.menuBarImage(for: $0.group.path, side: MenuBarLayout.iconSide)
            }) : nil
        )
    }

    private var sparkline: [Double] {
        let peak = max(model.recentSpeeds.max() ?? 0, Self.sparklineFloor)
        return model.recentSpeeds.map { ($0 / peak * Self.sparklineSteps).rounded() / Self.sparklineSteps }
    }

    private var accessibilityLabel: String {
        let down = formatter.speed(model.snapshot.speed.down)
        let up = formatter.speed(model.snapshot.speed.up)
        let today = formatter.size(model.snapshot.today.total)
        return String(localized: "Download \(down), upload \(up), today \(today)")
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        model.setVisible(true, .popover)
        let content = PopoverView(
            model: model,
            openProcesses: { [weak self] in self?.close(then: self?.openProcesses) },
            openSettings: { [weak self] in self?.close(then: self?.openSettings) }
        )
        let host = NSHostingController(rootView: content)
        popover.contentViewController = host
        // Место окна система выбирает по размеру в момент показа. Без готового размера окно
        // дорастало бы уже после показа, причём вверх, за край экрана.
        host.view.layoutSubtreeIfNeeded()
        popover.contentSize = host.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
    }

    private func close(then action: (() -> Void)?) {
        popover.performClose(nil)
        action?()
    }

    /// Закрытое окно не должно обновляться раз в секунду, поэтому содержимое убираем совсем.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        model.setVisible(false, .popover)
    }
}
