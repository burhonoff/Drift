import AppKit
import DriftEngine
import DriftMeasurement
import DriftStorage
import os
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings()
    private lazy var model = AppModel(settings: settings)
    private lazy var notifications = NotificationService(settings: settings)
    private let launchAtLogin = LaunchAtLogin()
    private var statusItem: StatusItemController?
    private var engine: TrafficEngine?
    private var networkPath: NetworkPathObserver?
    private var activity: NSObjectProtocol?
    private var signalSources: [DispatchSourceSignal] = []
    private var instanceLock: Int32?

    private lazy var processesWindow = WindowController(
        name: "processes", title: String(localized: "All Processes"),
        size: NSSize(width: 1320, height: 700), isResizable: true,
        onVisibilityChange: { [model] in model.setVisible($0, .processes) },
        content: { [model] in AnyView(ProcessesView(model: ProcessesModel(app: model))) }
    )
    private lazy var settingsWindow = WindowController(
        name: "settings", title: String(localized: "Settings"),
        size: NSSize(width: 520, height: 560), isResizable: false,
        content: { [unowned self] in
            AnyView(SettingsView(model: model, notifications: notifications, launchAtLogin: launchAtLogin))
        }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard isOnlyInstance() else { exit(0) }
        NSApp.mainMenu = MainMenu.make(target: self, openSettings: #selector(openSettings))
        notifications.onOpen = { [weak self] in self?.processesWindow.show() }
        notifications.start()
        let statusItem = StatusItemController(
            model: model,
            openProcesses: { [weak self] in self?.processesWindow.show() },
            openSettings: { [weak self] in self?.settingsWindow.show() }
        )
        self.statusItem = statusItem

        // Без этого App Nap растягивает секундный таймер. Сну компьютера не мешает.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Измерение скорости раз в секунду"
        )

        let networkPath = NetworkPathObserver { [model] in model.connection = $0 }
        self.networkPath = networkPath
        guard let store = openStore() else { return }
        let engine = TrafficEngine(
            reader: Self.makeReader(networkPath), processes: ProcessTrafficMonitor(), store: store
        ) { [model, statusItem, notifications] snapshot in
            model.apply(snapshot)
            statusItem.refresh()
            notifications.process(snapshot, isOnline: model.connection?.isOnline, network: model.connection?.network)
        }
        self.engine = engine
        model.engine = engine
        applyEngineSettings()
        engine.start()
        observeSystem()
        if !settings.didFinishFirstLaunch { DispatchQueue.main.async { self.welcome() } }
    }

    private nonisolated static func makeReader(_ networkPath: NetworkPathObserver) -> sending SystemCountersReader {
        SystemCountersReader(classifier: InterfaceClassifier(hotspots: { networkPath.hotspotInterfaces }))
    }

    /// Передаёт настройки движку сейчас и при каждом их изменении.
    private func applyEngineSettings() {
        let current = withObservationTracking { settings.engine } onChange: { [weak self] in
            // Уведомление приходит до записи нового значения, читаем его на следующем шаге.
            DispatchQueue.main.async { self?.applyEngineSettings() }
        }
        engine?.apply(current)
    }

    private func welcome() {
        settings.didFinishFirstLaunch = true
        let alert = NSAlert()
        alert.messageText = String(localized: "Launch Drift at login?")
        alert.informativeText = String(
            localized: "Drift counts traffic only while it’s running. You can change this later in Settings."
        )
        alert.addButton(withTitle: String(localized: "Launch at Login"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            launchAtLogin.set(true)
            if launchAtLogin.error != nil { settingsWindow.show() }
        }
        Task { await notifications.requestPermission() }
    }

    /// Приложение уже работает, а его открыли ещё раз: показываем главное окно.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        processesWindow.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.shutDown()
    }

    private static func dataFolder() throws -> URL {
        let folder = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: Bundle.main.bundleIdentifier ?? "Drift", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Две копии записывали бы один и тот же трафик в базу дважды. Система не даёт запустить вторую
    /// из Finder, но не из терминала или Xcode. Блокировка снимается сама даже после сбоя.
    private func isOnlyInstance() -> Bool {
        guard let folder = try? Self.dataFolder() else { return true }
        let path = folder.appending(path: "instance.lock").path(percentEncoded: false)
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return true }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { return false }
        instanceLock = descriptor
        return true
    }

    /// Если файл базы недоступен, приложение работает дальше, но история живёт до выхода.
    private func openStore() -> sending TrafficStore? {
        do {
            let folder = try Self.dataFolder()
            return try TrafficStore(path: folder.appending(path: "history.sqlite").path(percentEncoded: false))
        } catch {
            Logger(subsystem: "Drift", category: "app")
                .error("База недоступна: \(String(describing: error), privacy: .public)")
            model.isHistoryUnavailable = true
            return try? TrafficStore.inMemory()
        }
    }

    private func observeSystem() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(timeZoneDidChange), name: .NSSystemTimeZoneDidChange, object: nil
        )
        // `kill` и установщики обновлений завершают процесс сигналом: проходим обычный путь выхода.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
    }

    @objc private func willSleep() { engine?.saveNow() }

    @objc private func timeZoneDidChange() { NSTimeZone.resetSystemTimeZone() }

    @objc private func openSettings() { settingsWindow.show() }
}
