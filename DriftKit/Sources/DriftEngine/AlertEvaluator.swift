import DriftCore
import Foundation

public struct AlertSettings: Equatable, Sendable {
    /// Байты за день на одно приложение. `nil` — выключено, и так для всех порогов.
    public var appDailyLimit: UInt64?
    /// Скорость скачивания в фоне, байт/с.
    public var backgroundSpeed: Double?
    public var backgroundDuration: TimeInterval = 600
    public var notifiesNewApps = false
    public var dayLimit: UInt64?
    public var monthLimit: UInt64?
    /// Лимит на расчётный месяц только для раздачи с телефона.
    public var hotspotLimit: UInt64?
    /// Байты за день, которые одно приложение может передать в фоне через раздачу.
    public var hotspotBackgroundLimit: UInt64?
    public var notifiesConnection = true
    /// Приложения, о которых не уведомлять. На общие лимиты не влияет.
    public var excluded: Set<ProgramID> = []

    public init() {}
}

public enum Alert: Equatable, Sendable {
    public enum Period: String, Sendable {
        case day
        case month
        /// Расчётный месяц, только раздача с телефона.
        case hotspot
    }

    case appDailyLimit(ProgramGroup, used: UInt64)
    case backgroundDownload(ProgramGroup, speed: Double, duration: TimeInterval)
    /// Приложение расходует раздачу с телефона, пока с ним не работают.
    case hotspotBackground(ProgramGroup, used: UInt64)
    case newApp(ProgramGroup)
    /// `percent` — 80 или 100.
    case totalLimit(Period, percent: Int, used: UInt64, limit: UInt64)
    case connectionLost
    case connectionRestored
}

/// Решает, о чём уведомить. Время и данные приходят снаружи, показом занимается приложение.
public struct AlertEvaluator: Sendable {
    public struct Input: Sendable {
        public var day: DayKey
        public var monthStartDay: Int
        public var snapshot: TrafficSnapshot
        var uptime: TimeInterval { snapshot.uptime }

        /// Приложение, с которым человек сейчас работает.
        public var foreground: ProgramID?
        /// `nil`, пока состояние сети неизвестно.
        public var isOnline: Bool?
        /// Основная сеть сейчас.
        public var network: NetworkKind?

        public init(
            day: DayKey, monthStartDay: Int, snapshot: TrafficSnapshot,
            foreground: ProgramID?, isOnline: Bool?, network: NetworkKind? = nil
        ) {
            self.day = day
            self.monthStartDay = monthStartDay
            self.snapshot = snapshot
            self.foreground = foreground
            self.isOnline = isOnline
            self.network = network
        }
    }

    private struct Streak {
        let start: TimeInterval
        var lastFast: TimeInterval
    }

    /// Короткие провалы скорости не прерывают загрузку.
    static let allowedPause: TimeInterval = 15
    /// Столько связи не должно быть, чтобы это считалось обрывом, а не сменой сети.
    static let lostDelay: TimeInterval = 10
    static let restoredDelay: TimeInterval = 3
    static let connectionCooldown: TimeInterval = 900
    /// После сна замеры начинаются заново: сеть ещё поднимается, а загрузки прервались.
    static let maximumGap: TimeInterval = 5

    /// Что и за какой период уже показано. Сохраняется между запусками.
    public private(set) var shown: [String: String]

    private var streaks: [ProgramID: Streak] = [:]
    /// Примерный расход раздачи в фоне за день, байты.
    private var hotspotUse: (day: DayKey, bytes: [ProgramID: Double])?
    private var lastUptime: TimeInterval?
    private var connectionSince: (isOnline: Bool, time: TimeInterval)?
    private var wasOnline = false
    private var lastLost: TimeInterval?
    private var awaitsRestore = false

    public init(shown: [String: String] = [:]) { self.shown = shown }

    public mutating func evaluate(_ input: Input, settings: AlertSettings) -> [Alert] {
        var elapsed = lastUptime.map { input.uptime - $0 } ?? 0
        if elapsed > Self.maximumGap {
            streaks.removeAll()
            connectionSince = nil
            elapsed = 0
        }
        lastUptime = input.uptime
        return connection(input, settings) + totals(input, settings) + apps(input, settings)
            + hotspot(input, settings, elapsed: elapsed)
    }

    // MARK: - Приложения

    private mutating func apps(_ input: Input, _ settings: AlertSettings) -> [Alert] {
        var alerts: [Alert] = []
        if let limit = settings.appDailyLimit, limit > 0, let report = input.snapshot.todayReport {
            for group in report.groups where group.usage.traffic.total >= limit {
                guard !settings.excluded.contains(group.group.id),
                      markShown("app:\(group.group.id)", period: "\(input.day)|\(limit)") else { continue }
                alerts.append(.appDailyLimit(group.group, used: group.usage.traffic.total))
            }
        }
        alerts += background(input, settings)
        if settings.notifiesNewApps {
            alerts += input.snapshot.newGroups.filter { !settings.excluded.contains($0.id) }.map { .newApp($0) }
        }
        return alerts
    }

    private mutating func background(_ input: Input, _ settings: AlertSettings) -> [Alert] {
        guard let threshold = settings.backgroundSpeed, threshold > 0 else {
            streaks.removeAll()
            return []
        }
        var alerts: [Alert] = []
        if let foreground = input.foreground { streaks[foreground] = nil }
        for app in input.snapshot.active where app.speed.down >= threshold {
            let id = app.group.id
            guard id != input.foreground, !settings.excluded.contains(id) else { continue }
            var streak = streaks[id] ?? Streak(start: input.uptime, lastFast: input.uptime)
            streak.lastFast = input.uptime
            streaks[id] = streak
            let duration = input.uptime - streak.start
            if duration >= settings.backgroundDuration, markShown("background:\(id)", period: "\(input.day)") {
                alerts.append(.backgroundDownload(app.group, speed: app.speed.down, duration: duration))
            }
        }
        streaks = streaks.filter { input.uptime - $0.value.lastFast <= Self.allowedPause }
        return alerts
    }

    /// Объём складываем из скорости: раскладка за день не делит расход на фоновый и обычный.
    private mutating func hotspot(_ input: Input, _ settings: AlertSettings, elapsed: Double) -> [Alert] {
        guard let limit = settings.hotspotBackgroundLimit, limit > 0 else {
            hotspotUse = nil
            return []
        }
        var use = hotspotUse?.day == input.day ? hotspotUse?.bytes ?? [:] : [:]
        defer { hotspotUse = (input.day, use) }
        guard input.network == .hotspot else { return [] }
        var alerts: [Alert] = []
        for app in input.snapshot.active where app.group.id != input.foreground {
            let id = app.group.id
            guard !settings.excluded.contains(id) else { continue }
            let used = use[id, default: 0] + app.speed.total * max(elapsed, 0)
            use[id] = used
            if used >= Double(limit), markShown("hotspot:\(id)", period: "\(input.day)|\(limit)") {
                alerts.append(.hotspotBackground(app.group, used: UInt64(used)))
            }
        }
        return alerts
    }

    // MARK: - Общие лимиты

    private mutating func totals(_ input: Input, _ settings: AlertSettings) -> [Alert] {
        let month = BillingMonth.period(containing: input.day, startDay: input.monthStartDay).lowerBound
        let monthUse = input.snapshot.month
        return [
            total(.day, start: input.day, used: input.snapshot.today.total, limit: settings.dayLimit),
            total(.month, start: month, used: monthUse?.traffic.total ?? 0, limit: settings.monthLimit),
            total(
                .hotspot, start: month, used: monthUse?.networks[.hotspot]?.total ?? 0, limit: settings.hotspotLimit
            ),
        ].compactMap { $0 }
    }

    private mutating func total(_ period: Alert.Period, start: DayKey, used: UInt64, limit: UInt64?) -> Alert? {
        guard let limit, limit > 0 else { return nil }
        let key = "\(start)|\(limit)"
        if used >= limit {
            // Сразу после 100% сообщение о 80% уже не нужно.
            _ = markShown("total80:\(period.rawValue)", period: key)
            guard markShown("total100:\(period.rawValue)", period: key) else { return nil }
            return .totalLimit(period, percent: 100, used: used, limit: limit)
        }
        guard Double(used) >= Double(limit) * 0.8, markShown("total80:\(period.rawValue)", period: key) else {
            return nil
        }
        return .totalLimit(period, percent: 80, used: used, limit: limit)
    }

    // MARK: - Связь

    private mutating func connection(_ input: Input, _ settings: AlertSettings) -> [Alert] {
        guard let isOnline = input.isOnline else { return [] }
        if connectionSince?.isOnline != isOnline { connectionSince = (isOnline, input.uptime) }
        let duration = input.uptime - (connectionSince?.time ?? input.uptime)
        if isOnline {
            wasOnline = true
            guard awaitsRestore, duration >= Self.restoredDelay else { return [] }
            awaitsRestore = false
            return settings.notifiesConnection ? [.connectionRestored] : []
        }
        // Обрыв бывает только после работающей связи: запуск без сети — не событие.
        guard wasOnline, duration >= Self.lostDelay else { return [] }
        wasOnline = false
        guard settings.notifiesConnection,
              lastLost.map({ input.uptime - $0 >= Self.connectionCooldown }) ?? true else { return [] }
        lastLost = input.uptime
        awaitsRestore = true
        return [.connectionLost]
    }

    /// `false`, если за этот период уже показывали.
    private mutating func markShown(_ id: String, period: String) -> Bool {
        guard shown[id] != period else { return false }
        shown[id] = period
        return true
    }
}
