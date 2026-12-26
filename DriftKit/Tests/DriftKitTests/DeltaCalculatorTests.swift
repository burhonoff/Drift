import DriftCore
import DriftMeasurement
import Testing

@Suite("Расчёт разницы")
struct DeltaCalculatorTests {
    private func counters(
        name: String = "en0", index: UInt32 = 1, kind: NetworkKind = .wifi, _ down: UInt64, _ up: UInt64
    ) -> InterfaceCounters {
        InterfaceCounters(name: name, index: index, kind: kind, bytes: Traffic(down: down, up: up))
    }

    @Test("Первый замер только задаёт базу")
    func firstSample() {
        var calculator = DeltaCalculator()
        #expect(calculator.update(with: [counters(46_000_000_000, 1_000)]).isEmpty)
    }

    @Test("Приращения складываются между замерами")
    func deltas() {
        var calculator = DeltaCalculator()
        _ = calculator.update(with: [counters(1_000, 100)])
        #expect(calculator.update(with: [counters(1_500, 120)]) == [.wifi: Traffic(down: 500, up: 20)])
        #expect(calculator.update(with: [counters(1_500, 130)]) == [.wifi: Traffic(down: 0, up: 10)])
    }

    @Test("Переход через 4 ГБ не теряет байты")
    func crossesFourGigabytes() {
        var calculator = DeltaCalculator()
        let limit = UInt64(UInt32.max)
        _ = calculator.update(with: [counters(limit - 10, 0)])
        #expect(calculator.update(with: [counters(limit + 90, 0)]) == [.wifi: Traffic(down: 100, up: 0)])
    }

    @Test("Сброс счётчика задаёт новую базу", arguments: [(UInt64(50), UInt64(5)), (50, 9_999), (99_999, 5)])
    func reset(down: UInt64, up: UInt64) {
        var calculator = DeltaCalculator()
        _ = calculator.update(with: [counters(10_000, 1_000)])
        #expect(calculator.update(with: [counters(down, up)]).isEmpty)
        #expect(
            calculator.update(with: [counters(down + 7, up + 3)]) == [.wifi: Traffic(down: 7, up: 3)]
        )
    }

    @Test("Адаптер подключили заново: счётчик больше, но индекс другой")
    func reconnectedWithNewIndex() {
        var calculator = DeltaCalculator()
        _ = calculator.update(with: [counters(index: 1, 100, 100)])
        #expect(calculator.update(with: [counters(index: 2, 5_000, 5_000)]).isEmpty)
    }

    @Test("Интерфейс пропал и вернулся: скачка нет")
    func disappeared() {
        var calculator = DeltaCalculator()
        _ = calculator.update(with: [counters(100, 100)])
        #expect(calculator.update(with: []).isEmpty)
        #expect(calculator.update(with: [counters(9_000, 9_000)]).isEmpty)
    }

    @Test("Wi-Fi и кабель считаются отдельно, новый интерфейс не даёт скачка")
    func networkSwitch() {
        var calculator = DeltaCalculator()
        _ = calculator.update(with: [counters(100, 100)])
        let appeared = calculator.update(with: [
            counters(150, 100), counters(name: "en7", index: 2, kind: .ethernet, 8_000_000, 0),
        ])
        #expect(appeared == [.wifi: Traffic(down: 50, up: 0)])
        let both = calculator.update(with: [
            counters(151, 100), counters(name: "en7", index: 2, kind: .ethernet, 8_000_002, 0),
        ])
        #expect(both == [.wifi: Traffic(down: 1, up: 0), .ethernet: Traffic(down: 2, up: 0)])
    }
}
