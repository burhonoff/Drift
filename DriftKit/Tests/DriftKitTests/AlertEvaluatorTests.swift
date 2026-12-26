import DriftCore
import DriftEngine
import Foundation
import Testing

@Suite("Правила уведомлений")
struct AlertEvaluatorTests {
    private let day = DayKey(year: 2026, month: 12, day: 25)
    private let app = ProgramGroup(id: ProgramID("app"), name: "app", path: nil)

    private func input(
        at uptime: TimeInterval, day: DayKey? = nil, used: UInt64 = 0, today: UInt64 = 0, month: UInt64 = 0,
        hotspot: UInt64 = 0, network: NetworkKind? = nil, speed: Double = 0, foreground: String? = nil, isOnline: Bool? = nil
    ) -> AlertEvaluator.Input {
        var snapshot = TrafficSnapshot()
        snapshot.uptime = uptime
        snapshot.today = Traffic(down: today, up: 0)
        let current = day ?? self.day
        snapshot.month = MonthUsage(
            days: BillingMonth.period(containing: current, startDay: 10), today: current, firstDay: current,
            networks: [.wifi: Traffic(down: month, up: 0), .hotspot: Traffic(down: hotspot, up: 0)]
        )
        snapshot.todayReport = UsageReport(total: .zero, programs: [.make("app", down: used)])
        if speed > 0 { snapshot.active = [GroupSpeed(group: app, kind: .app, speed: Speed(down: speed))] }
        return AlertEvaluator.Input(
            day: current, monthStartDay: 10, snapshot: snapshot,
            foreground: foreground.map { ProgramID($0) }, isOnline: isOnline, network: network
        )
    }

    @Test("Лимит раздачи не зависит от остальных сетей")
    func hotspotLimit() {
        var settings = AlertSettings()
        settings.hotspotLimit = 100
        var evaluator = AlertEvaluator()
        #expect(evaluator.evaluate(input(at: 0, month: 5000, hotspot: 79), settings: settings).isEmpty)
        #expect(evaluator.evaluate(input(at: 1, hotspot: 80), settings: settings)
            == [.totalLimit(.hotspot, percent: 80, used: 80, limit: 100)])
        #expect(evaluator.evaluate(input(at: 2, hotspot: 120), settings: settings)
            == [.totalLimit(.hotspot, percent: 100, used: 120, limit: 100)])
        #expect(evaluator.evaluate(input(at: 3, hotspot: 130), settings: settings).isEmpty)
    }

    /// Секунды, на которых пришло предупреждение о расходе раздачи в фоне: 10 байт в секунду, порог 100.
    private func hotspotAlerts(
        until end: Int, network: (Int) -> NetworkKind = { _ in .hotspot }, foreground: (Int) -> String? = { _ in nil },
        excluded: Set<ProgramID> = [], uptime: (Int) -> Double = { Double($0) }
    ) -> [Int] {
        var settings = AlertSettings()
        settings.hotspotBackgroundLimit = 100
        settings.excluded = excluded
        var evaluator = AlertEvaluator()
        return (0...end).filter {
            !evaluator.evaluate(
                input(at: uptime($0), network: network($0), speed: 10, foreground: foreground($0)), settings: settings
            ).isEmpty
        }
    }

    @Test("Фоновый расход раздачи: один раз в день, не для Wi-Fi, активного приложения и исключений")
    func hotspotBackground() {
        #expect(hotspotAlerts(until: 60) == [10])
        #expect(hotspotAlerts(until: 60, network: { _ in .wifi }).isEmpty)
        #expect(hotspotAlerts(until: 60, foreground: { _ in "app" }).isEmpty)
        #expect(hotspotAlerts(until: 60, excluded: [app.id]).isEmpty)
        // Переход на Wi-Fi и обратно не сбрасывает уже потраченное.
        #expect(hotspotAlerts(until: 60, network: { (5..<25).contains($0) ? .wifi : .hotspot }) == [30])
        // Часы сна в расход не попадают.
        #expect(hotspotAlerts(until: 60, uptime: { Double($0) + ($0 > 5 ? 9000 : 0) }) == [11])
    }

    @Test("Лимит приложения: раз в день, снова на следующий день, исключения молчат")
    func appDailyLimit() {
        var settings = AlertSettings()
        settings.appDailyLimit = 100
        var evaluator = AlertEvaluator()
        #expect(evaluator.evaluate(input(at: 0, used: 99), settings: settings).isEmpty)
        #expect(evaluator.evaluate(input(at: 1, used: 100), settings: settings) == [.appDailyLimit(app, used: 100)])
        #expect(evaluator.evaluate(input(at: 2, used: 500), settings: settings).isEmpty)
        // После перезапуска приложения показанное помнится.
        var restarted = AlertEvaluator(shown: evaluator.shown)
        #expect(restarted.evaluate(input(at: 0, used: 500), settings: settings).isEmpty)
        let tomorrow = day.adding(days: 1)
        #expect(restarted.evaluate(input(at: 1, day: tomorrow, used: 100), settings: settings).count == 1)
        settings.excluded = [app.id]
        #expect(restarted.evaluate(input(at: 2, day: tomorrow.adding(days: 1), used: 900), settings: settings).isEmpty)
    }

    @Test("Общий лимит: 80%, потом 100%, по одному разу")
    func totalLimit() {
        var settings = AlertSettings()
        settings.monthLimit = 1000
        var evaluator = AlertEvaluator()
        #expect(evaluator.evaluate(input(at: 0, month: 799), settings: settings).isEmpty)
        #expect(evaluator.evaluate(input(at: 1, month: 800), settings: settings)
            == [.totalLimit(.month, percent: 80, used: 800, limit: 1000)])
        #expect(evaluator.evaluate(input(at: 2, month: 990), settings: settings).isEmpty)
        #expect(evaluator.evaluate(input(at: 3, month: 1000), settings: settings)
            == [.totalLimit(.month, percent: 100, used: 1000, limit: 1000)])
        // Новый день того же расчётного месяца молчит, новый месяц (с 10 января) начинает заново.
        let january = DayKey(year: 2027, month: 1, day: 9)
        #expect(evaluator.evaluate(input(at: 4, day: january, month: 1100), settings: settings).isEmpty)
        #expect(evaluator.evaluate(input(at: 5, day: january.adding(days: 1), month: 850), settings: settings).count == 1)
    }

    @Test("Сразу больше 100%: одно сообщение, а не два")
    func jumpOverLimit() {
        var settings = AlertSettings()
        settings.dayLimit = 100
        var evaluator = AlertEvaluator()
        #expect(evaluator.evaluate(input(at: 0, today: 150), settings: settings)
            == [.totalLimit(.day, percent: 100, used: 150, limit: 100)])
        #expect(evaluator.evaluate(input(at: 1, today: 160), settings: settings).isEmpty)
    }

    /// Секунды, на которых пришло уведомление о фоновой загрузке.
    private func backgroundAlerts(
        until end: Int, speed: (Int) -> Double, foreground: (Int) -> String? = { _ in nil },
        uptime: (Int) -> Double = { Double($0) }
    ) -> [Int] {
        var settings = AlertSettings()
        settings.backgroundSpeed = 1000
        settings.backgroundDuration = 60
        var evaluator = AlertEvaluator()
        return (0...end).filter { second in
            !evaluator.evaluate(
                input(at: uptime(second), speed: speed(second), foreground: foreground(second)), settings: settings
            ).isEmpty
        }
    }

    @Test("Фоновая загрузка: долго и быстро, один раз за день")
    func backgroundDownload() {
        #expect(backgroundAlerts(until: 300, speed: { _ in 2000 }) == [60])
        #expect(backgroundAlerts(until: 300, speed: { _ in 900 }) == [])
    }

    @Test("Короткий провал не прерывает загрузку, длинный прерывает")
    func backgroundPause() {
        #expect(backgroundAlerts(until: 100, speed: { (30..<40).contains($0) ? 0 : 2000 }) == [60])
        #expect(backgroundAlerts(until: 150, speed: { (30..<60).contains($0) ? 0 : 2000 }) == [120])
    }

    @Test("Активное приложение и сон не считаются фоновой загрузкой")
    func backgroundForeground() {
        #expect(backgroundAlerts(until: 200, speed: { _ in 2000 }, foreground: { $0 <= 50 ? "app" : nil }) == [111])
        #expect(backgroundAlerts(
            until: 100, speed: { _ in 2000 }, uptime: { Double($0) + ($0 > 30 ? 3600 : 0) }
        ) == [91])
    }

    @Test("Новое приложение: только если включено")
    func newApp() {
        var evaluator = AlertEvaluator()
        var settings = AlertSettings()
        var input = input(at: 0)
        input.snapshot.newGroups = [app]
        #expect(evaluator.evaluate(input, settings: settings).isEmpty)
        settings.notifiesNewApps = true
        #expect(evaluator.evaluate(input, settings: settings) == [.newApp(app)])
    }

    /// Уведомления о связи по секундам.
    private func connectionAlerts(until end: Int, isOnline: (Int) -> Bool, uptime: (Int) -> Double = { Double($0) }) -> [Int: Alert] {
        var evaluator = AlertEvaluator()
        var result: [Int: Alert] = [:]
        for second in 0...end {
            let alerts = evaluator.evaluate(
                input(at: uptime(second), isOnline: isOnline(second)), settings: AlertSettings()
            )
            if let alert = alerts.first { result[second] = alert }
        }
        return result
    }

    @Test("Обрыв и восстановление связи")
    func connection() {
        #expect(connectionAlerts(until: 60) { !(10..<40).contains($0) } == [20: .connectionLost, 43: .connectionRestored])
    }

    @Test("Короткий сбой, запуск без сети и пробуждение не считаются обрывом")
    func falseConnectionAlerts() {
        #expect(connectionAlerts(until: 60) { !(10..<18).contains($0) }.isEmpty)
        #expect(connectionAlerts(until: 60) { $0 > 40 }.isEmpty)
        // Сон на 5-й секунде, после него сеть поднимается ещё 8 секунд.
        #expect(connectionAlerts(until: 60, isOnline: { !(4..<14).contains($0) }, uptime: { Double($0) + ($0 > 5 ? 9000 : 0) }).isEmpty)
    }

    @Test("Частые обрывы дают одно сообщение за 15 минут")
    func connectionCooldown() {
        let alerts = connectionAlerts(until: 1100) { $0 % 100 < 50 }
        #expect(alerts.filter { $0.value == .connectionLost }.keys.sorted() == [60, 960])
        #expect(alerts.filter { $0.value == .connectionRestored }.keys.sorted() == [103, 1003])
    }
}
