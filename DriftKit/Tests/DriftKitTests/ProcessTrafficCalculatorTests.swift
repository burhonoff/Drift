import DriftCore
import Testing
@testable import DriftMeasurement

@Suite("Приращения по процессам")
struct ProcessTrafficCalculatorTests {
    private final class Clock {
        var startTimes: [Int32: Int64] = [1: 100, 2: 200, 3: 300]
    }

    private static let internet = FlowPath.physical(interface: "en0", isLocal: false)
    private let clock = Clock()

    private func makeCalculator() -> ProcessTrafficCalculator {
        ProcessTrafficCalculator { [clock] in clock.startTimes[$0] }
    }

    private func process(
        _ pid: Int32, _ down: UInt64, name: String = "app", flows: [(Int, FlowPath, UInt64)] = []
    ) -> NettopProcess {
        NettopProcess(pid: pid, name: name, bytes: Traffic(down: down, up: 0), flows: flows.map {
            NettopFlow(id: $0.0, path: $0.1, bytes: Traffic(down: $0.2, up: 0))
        })
    }

    private func total(_ deltas: [ProcessDelta]) -> UInt64 {
        deltas.flatMap(\.traffic.values).reduce(0) { $0 + $1.down }
    }

    @Test("Накопленное до запуска не считается, новый процесс считается с нуля")
    func baseline() {
        var calculator = makeCalculator()
        #expect(calculator.update(with: [process(1, 5_000)]).isEmpty)
        let deltas = calculator.update(with: [process(1, 5_100), process(2, 40)])
        #expect(deltas.map(\.process) == [
            ProcessInstance(pid: 1, startTime: 100), ProcessInstance(pid: 2, startTime: 200),
        ])
        #expect(deltas.map { total([$0]) } == [100, 40])
        #expect(calculator.update(with: [process(1, 5_100), process(2, 40)]).isEmpty)
    }

    @Test("Закрытие соединения не даёт ни отрицательного, ни повторного расхода")
    func closedConnection() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 100, flows: [(1, Self.internet, 60), (2, .tunnel, 40)])])
        // Туннельное соединение скачало ещё 50 и закрылось между замерами.
        let closing = calculator.update(with: [process(1, 160, flows: [(1, Self.internet, 70)])])
        #expect(closing.first?.traffic == [
            Self.internet: Traffic(down: 10, up: 0), .tunnel: Traffic(down: 50, up: 0),
        ])
        #expect(calculator.update(with: [process(1, 160, flows: [(1, Self.internet, 70)])]).isEmpty)
        #expect(calculator.update(with: [process(1, 160)]).isEmpty)
        #expect(total(calculator.update(with: [process(1, 165, flows: [(3, Self.internet, 5)])])) == 5)
    }

    @Test("Повтор PID: новый процесс считается с нуля, даже если имя то же")
    func reusedPID() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 1_000)])
        clock.startTimes[1] = 999
        let deltas = calculator.update(with: [process(1, 1_200)])
        #expect(deltas.first?.process == ProcessInstance(pid: 1, startTime: 999))
        #expect(total(deltas) == 1_200)
    }

    @Test("Завершившийся процесс остаётся собой, пока виден в nettop")
    func finishedProcess() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 1_000)])
        clock.startTimes[1] = nil
        let deltas = calculator.update(with: [process(1, 1_030)])
        #expect(deltas.first?.process == ProcessInstance(pid: 1, startTime: 100))
        #expect(total(deltas) == 30)
    }

    @Test("Перезапуск nettop: закрытые соединения выпали из суммы, открытые продолжаются")
    func sourceRestart() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 1_000, flows: [(1, Self.internet, 300)]), process(2, 500)])
        calculator.sourceRestarted()
        // Соединение 1 выросло на 50, соединение 2 открылось в паузе. Процесс 3 новый.
        let deltas = calculator.update(with: [
            process(1, 370, flows: [(1, Self.internet, 350), (2, Self.internet, 20)]),
            process(2, 0),
            process(3, 7, flows: [(3, Self.internet, 7)]),
        ])
        #expect(deltas.map { total([$0]) } == [70, 7])
        #expect(total(calculator.update(with: [process(1, 380, flows: [(1, Self.internet, 360)])])) == 10)
    }

    @Test("Уменьшение суммы у живого процесса не превращается в повторный расход")
    func decrease() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 1_000, flows: [(1, Self.internet, 900)])])
        #expect(calculator.update(with: [process(1, 900, flows: [(1, Self.internet, 900)])]).isEmpty)
        #expect(total(calculator.update(with: [process(1, 910, flows: [(1, Self.internet, 910)])])) == 10)
    }

    @Test("Смена имени процесса (exec) продолжает тот же счётчик")
    func rename() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 1_000, name: "sh")])
        #expect(total(calculator.update(with: [process(1, 1_010, name: "curl")])) == 10)
    }

    @Test("Прямая связь между устройствами не учитывается")
    func ignoredPath() {
        var calculator = makeCalculator()
        _ = calculator.update(with: [process(1, 0)])
        let deltas = calculator.update(with: [process(1, 130, flows: [(1, .ignored, 100), (2, Self.internet, 30)])])
        #expect(deltas.first?.traffic == [Self.internet: Traffic(down: 30, up: 0)])
    }

    @Test("Сохранённый вывод: загрузка 10 МБ через VPN")
    func fixture() throws {
        var parser = NettopParser()
        parser.feed(try Fixture.nettop("nettop-vpn"))
        var calculator = makeCalculator()
        let deltas = parser.takeSamples(isIdle: true).flatMap { calculator.update(with: $0) }
        let python = deltas.filter { $0.name == "Python" }
        #expect(python.map(\.traffic) == [[.tunnel: Traffic(down: 10_019_005, up: 434)]])
        #expect(total(deltas.filter { $0.name == "PanGPS" }) == 170_729_408 - 159_989_148)
        #expect(!deltas.contains { $0.name == "Google Chrome H" })
    }
}
