import AppKit
import SwiftUI

/// Обычное окно с содержимым на SwiftUI. Содержимое живёт, только пока окно открыто.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
    private let title: String
    private let name: String
    private let size: NSSize
    private let isResizable: Bool
    private let content: () -> AnyView
    private let onVisibilityChange: (Bool) -> Void
    private var window: NSWindow?

    init(
        name: String, title: String, size: NSSize, isResizable: Bool,
        onVisibilityChange: @escaping (Bool) -> Void = { _ in }, content: @escaping () -> AnyView
    ) {
        self.name = name
        self.title = title
        self.size = size
        self.isResizable = isResizable
        self.onVisibilityChange = onVisibilityChange
        self.content = content
    }

    func show() {
        if window == nil {
            var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
            if isResizable { style.insert(.resizable) }
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false
            )
            window.title = title
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: content())
            window.setContentSize(size)
            window.center()
            window.setFrameAutosaveName(name)
            window.delegate = self
            self.window = window
            onVisibilityChange(true)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window?.delegate = nil
        window = nil
        onVisibilityChange(false)
    }
}
