import AppKit
import DriftCore

/// Значки приложений по пути к файлу.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    private static var small: [String: CGImage] = [:]

    static func icon(for path: String?) -> NSImage {
        let key = path ?? ""
        if let ready = cache[key] { return ready }
        let icon: NSImage = if let path, FileManager.default.fileExists(atPath: path) {
            // Safari лежит в «Программах» как ссылка, без этого на значке была бы стрелка.
            NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false))
        } else {
            NSWorkspace.shared.icon(for: .unixExecutable)
        }
        if cache.count > 500 { cache.removeAll() }
        cache[key] = icon
        return icon
    }

    /// Растровая копия для строки меню: рисовать полный значок каждую секунду дорого.
    static func menuBarImage(for path: String?, side: CGFloat) -> CGImage? {
        let key = path ?? ""
        if let ready = small[key] { return ready }
        let pixels = Int(side * 2)
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon(for: path).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        if small.count > 100 { small.removeAll() }
        small[key] = context.makeImage()
        return small[key]
    }
}

extension ProgramGroup {
    @MainActor private static var names: [String: String] = [:]

    /// Имя, как в Finder: у приложений Apple оно переведено на язык системы.
    @MainActor var displayName: String {
        guard let path, path.hasSuffix(".app") else { return name }
        if let ready = Self.names[path] { return ready }
        var result = FileManager.default.displayName(atPath: path)
        if result.hasSuffix(".app") { result.removeLast(4) }
        Self.names[path] = result
        return result
    }
}
