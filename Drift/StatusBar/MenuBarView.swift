import AppKit

/// Содержимое значка в строке меню.
///
/// Готовая картинка кладётся прямо в слой, минуя обычную перерисовку `NSView`: та заставляет
/// AppKit заново рисовать копии значка для всех экранов и рабочих столов (больше 1% CPU).
/// Когда система сама снимает копию, слой рисует содержимое в цветах того экрана.
@MainActor
final class MenuBarView: NSView {
    /// Меняется вместе с единицами скорости.
    var layout: MenuBarLayout
    private let contentLayer = ContentLayer()
    private var content = MenuBarContent()
    private var isRedrawScheduled = false
    /// Готовые картинки для тёмной и светлой строки меню: копий бывает больше десяти, вариантов два.
    private var images: [Bool: CGImage] = [:]

    init(layout: MenuBarLayout) {
        self.layout = layout
        super.init(frame: .zero)
        wantsLayer = true
        contentLayer.view = self
        layer?.addSublayer(contentLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) не поддерживается") }

    func contentWidth(of content: MenuBarContent) -> CGFloat { layout.width(of: content) }

    func show(_ content: MenuBarContent) {
        self.content = content
        images.removeAll(keepingCapacity: true)
        updateLayer(scale: scale)
    }

    /// Клики обрабатывает кнопка под этим видом.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        images.removeAll(keepingCapacity: true)
        scheduleRedraw()
    }

    /// Пока снимаются копии, система много раз временно меняет оформление и возвращает прежнее.
    /// Ждём конца цикла событий и рисуем один раз, уже в настоящем оформлении.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        scheduleRedraw()
    }

    private func scheduleRedraw() {
        guard !isRedrawScheduled else { return }
        isRedrawScheduled = true
        DispatchQueue.main.async { [self] in
            isRedrawScheduled = false
            updateLayer(scale: scale)
        }
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func updateLayer(scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.frame = bounds
        contentLayer.contentsScale = scale
        contentLayer.contents = image(scale: scale)
        CATransaction.commit()
    }

    /// Картинка в цветах текущего оформления.
    private func image(scale: CGFloat) -> CGImage? {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let ready = images[isDark] { return ready }
        let size = bounds.size
        guard size.width > 0, size.height > 0,
              let context = CGContext(
                  data: nil,
                  width: Int((size.width * scale).rounded(.up)),
                  height: Int((size.height * scale).rounded(.up)),
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        layout.draw(content, color: isDark ? .white : .black.withAlphaComponent(0.85), height: size.height)
        NSGraphicsContext.restoreGraphicsState()
        images[isDark] = context.makeImage()
        return images[isDark]
    }

    fileprivate func drawCopy(in context: CGContext) {
        guard let image = image(scale: scale) else { return }
        context.draw(image, in: bounds)
    }

    private final class ContentLayer: CALayer {
        nonisolated(unsafe) weak var view: MenuBarView?

        /// Вызывается, только когда AppKit снимает копию, всегда на главном потоке.
        override func render(in context: CGContext) {
            nonisolated(unsafe) let context = context
            let view = view
            MainActor.assumeIsolated { view?.drawCopy(in: context) }
        }
    }
}
