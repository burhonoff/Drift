// Рисует значок приложения. Запуск из корня проекта: swift scripts/make-icon.swift
import AppKit

let folder = URL(filePath: "Drift/Assets.xcassets/AppIcon.appiconset")

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()

    // Поля и скругление по сетке значков macOS.
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(
        starting: NSColor(srgbRed: 0.13, green: 0.17, blue: 0.30, alpha: 1),
        ending: NSColor(srgbRed: 0.05, green: 0.07, blue: 0.14, alpha: 1)
    )!.draw(in: plate, angle: -90)

    func arrow(x: CGFloat, from tail: CGFloat, to tip: CGFloat, color: NSColor) {
        let direction: CGFloat = tip > tail ? 1 : -1
        let path = NSBezierPath()
        path.lineWidth = 84
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: x, y: tail))
        path.line(to: NSPoint(x: x, y: tip))
        path.move(to: NSPoint(x: x - 112, y: tip - 112 * direction))
        path.line(to: NSPoint(x: x, y: tip))
        path.line(to: NSPoint(x: x + 112, y: tip - 112 * direction))
        color.setStroke()
        path.stroke()
    }
    arrow(x: 372, from: 712, to: 312, color: NSColor(srgbRed: 0.27, green: 0.62, blue: 1, alpha: 1))
    arrow(x: 652, from: 312, to: 712, color: NSColor(srgbRed: 1, green: 0.62, blue: 0.24, alpha: 1))
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-\(size)@\(scale)x.png"
        try draw(size * scale).write(to: folder.appending(path: name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appending(path: "Contents.json"))
