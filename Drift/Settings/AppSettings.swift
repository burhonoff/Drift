import DriftCore
import DriftEngine
import Foundation
import Observation

/// Настройки приложения. Каждое изменение сразу сохраняется в UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let gigabyte = 1_000_000_000.0
    static let megabyte = 1_000_000.0

    @ObservationIgnored private let defaults: UserDefaults

    // Строка меню
    var showsSpeed: Bool { didSet { save(showsSpeed, "menuBar.speed") } }
    var showsToday: Bool { didSet { save(showsToday, "menuBar.today") } }
    var showsSparkline: Bool { didSet { save(showsSparkline, "menuBar.sparkline") } }
    var showsActiveApp: Bool { didSet { save(showsActiveApp, "menuBar.activeApp") } }

    // Основные
    var speedUnit: SpeedUnit { didSet { save(speedUnit.rawValue, "speedUnit") } }
    var monthStartDay: Int { didSet { save(monthStartDay, "monthStartDay") } }
    /// `0` — хранить всегда.
    var keepDays: Int { didSet { save(keepDays, "keepDays") } }
    var pingHost: String { didSet { save(pingHost, "pingHost") } }

    // Уведомления
    var alertsOnAppLimit: Bool { didSet { save(alertsOnAppLimit, "alerts.appLimit") } }
    var appLimitGB: Double { didSet { save(appLimitGB, "alerts.appLimitGB") } }
    var alertsOnBackground: Bool { didSet { save(alertsOnBackground, "alerts.background") } }
    var backgroundSpeedMB: Double { didSet { save(backgroundSpeedMB, "alerts.backgroundSpeedMB") } }
    var backgroundMinutes: Int { didSet { save(backgroundMinutes, "alerts.backgroundMinutes") } }
    var alertsOnNewApps: Bool { didSet { save(alertsOnNewApps, "alerts.newApps") } }
    var alertsOnDayLimit: Bool { didSet { save(alertsOnDayLimit, "alerts.dayLimit") } }
    var dayLimitGB: Double { didSet { save(dayLimitGB, "alerts.dayLimitGB") } }
    var alertsOnMonthLimit: Bool { didSet { save(alertsOnMonthLimit, "alerts.monthLimit") } }
    var monthLimitGB: Double { didSet { save(monthLimitGB, "alerts.monthLimitGB") } }
    /// Лимит на расчётный месяц только для раздачи с телефона.
    var alertsOnHotspotLimit: Bool { didSet { save(alertsOnHotspotLimit, "alerts.hotspotLimit") } }
    var hotspotLimitGB: Double { didSet { save(hotspotLimitGB, "alerts.hotspotLimitGB") } }
    var alertsOnHotspotBackground: Bool { didSet { save(alertsOnHotspotBackground, "alerts.hotspotBackground") } }
    var hotspotBackgroundMB: Double { didSet { save(hotspotBackgroundMB, "alerts.hotspotBackgroundMB") } }
    var alertsOnConnection: Bool { didSet { save(alertsOnConnection, "alerts.connection") } }
    /// Приложения без уведомлений: идентификатор и имя для показа в настройках.
    var excludedApps: [String: String] { didSet { save(excludedApps, "alerts.excluded") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults.object(forKey: key) as? T ?? fallback }
        // Числа, заданные через `defaults write` или аргументы запуска, приходят строками.
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        showsSpeed = flag("menuBar.speed", true)
        showsToday = flag("menuBar.today", true)
        showsSparkline = flag("menuBar.sparkline", true)
        showsActiveApp = flag("menuBar.activeApp", true)
        speedUnit = SpeedUnit(rawValue: value("speedUnit", "")) ?? .bytes
        monthStartDay = min(max(value("monthStartDay", 1), 1), 31)
        keepDays = max(value("keepDays", 365), 0)
        pingHost = value("pingHost", "1.1.1.1")
        alertsOnAppLimit = flag("alerts.appLimit", true)
        appLimitGB = value("alerts.appLimitGB", 10)
        alertsOnBackground = flag("alerts.background", true)
        backgroundSpeedMB = value("alerts.backgroundSpeedMB", 2)
        backgroundMinutes = value("alerts.backgroundMinutes", 10)
        alertsOnNewApps = flag("alerts.newApps", false)
        alertsOnDayLimit = flag("alerts.dayLimit", false)
        dayLimitGB = value("alerts.dayLimitGB", 10)
        alertsOnMonthLimit = flag("alerts.monthLimit", false)
        monthLimitGB = value("alerts.monthLimitGB", 100)
        alertsOnHotspotLimit = flag("alerts.hotspotLimit", false)
        hotspotLimitGB = value("alerts.hotspotLimitGB", 10)
        alertsOnHotspotBackground = flag("alerts.hotspotBackground", true)
        hotspotBackgroundMB = value("alerts.hotspotBackgroundMB", 200)
        alertsOnConnection = flag("alerts.connection", true)
        excludedApps = value("alerts.excluded", [:])
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }

    var formatter: UnitFormatter {
        UnitFormatter(
            language: Bundle.main.preferredLocalizations.first == "ru" ? .russian : .english, speedUnit: speedUnit
        )
    }

    var engine: EngineSettings {
        EngineSettings(monthStartDay: monthStartDay, keepDays: keepDays > 0 ? keepDays : nil)
    }

    var alerts: AlertSettings {
        func bytes(_ isOn: Bool, _ gigabytes: Double) -> UInt64? {
            isOn && gigabytes > 0 ? UInt64(min(gigabytes, 1_000_000) * Self.gigabyte) : nil
        }
        var result = AlertSettings()
        result.appDailyLimit = bytes(alertsOnAppLimit, appLimitGB)
        result.backgroundSpeed = alertsOnBackground && backgroundSpeedMB > 0 ? backgroundSpeedMB * Self.megabyte : nil
        result.backgroundDuration = Double(max(backgroundMinutes, 1)) * 60
        result.notifiesNewApps = alertsOnNewApps
        result.dayLimit = bytes(alertsOnDayLimit, dayLimitGB)
        result.monthLimit = bytes(alertsOnMonthLimit, monthLimitGB)
        result.hotspotLimit = bytes(alertsOnHotspotLimit, hotspotLimitGB)
        result.hotspotBackgroundLimit = bytes(alertsOnHotspotBackground, hotspotBackgroundMB / 1000)
        result.notifiesConnection = alertsOnConnection
        result.excluded = Set(excludedApps.keys.map { ProgramID($0) })
        return result
    }

    func isExcluded(_ group: ProgramGroup) -> Bool { excludedApps[group.id.rawValue] != nil }

    func setExcluded(_ isExcluded: Bool, _ group: ProgramGroup) {
        excludedApps[group.id.rawValue] = isExcluded ? group.displayName : nil
    }

    /// Что уже показано в уведомлениях, чтобы не повторяться после перезапуска.
    var shownAlerts: [String: String] {
        get { defaults.dictionary(forKey: "alerts.shown") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "alerts.shown") }
    }

    var didFinishFirstLaunch: Bool {
        get { defaults.bool(forKey: "didFinishFirstLaunch") }
        set { defaults.set(newValue, forKey: "didFinishFirstLaunch") }
    }
}
