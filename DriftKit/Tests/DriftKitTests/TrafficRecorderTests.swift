import DriftCore
import DriftMeasurement
import DriftStorage
import Foundation
import Testing
@testable import DriftEngine

@Suite("Учёт: полночь, сон, запись")
struct TrafficRecorderTests {
    private final class FakeReader: InterfaceCountersReading {
        var down: UInt64? = 1_000_000

        func read() -> [InterfaceCounters]? {
            down.map { [InterfaceCounters(name: "en0", index: 1, kind: .wifi, bytes: Traffic(down: $0, up: 0))] }
        }
    }

    private final class FakeProcesses: ProcessTrafficReading {
        var next = ProcessReading.unavailable

        var isDetailed = false

        func read(uptime: TimeInterval) -> ProcessReading { next }
        func runningProcesses() -> [RunningProcess] { [RunningProcess(pid: 7, startTime: 1, program: ProgramID("app"))] }
        func setDetailed(_ isDetailed: Bool) { self.isDetailed = isDetailed }
        func stop() {}
    }

    private final class FakeStore: TrafficStoring {
        var saved: [UsageKey: Usage] = [:]
        var known: [ProgramID: Program] = [:]
        var writes = 0
        var compactions = 0
        var error: Error?

        func add(_ entries: [UsageKey: Usage], programs: [Program], at time: Int64) throws {
            if let error { throw error }
            writes += 1
            saved.merge(entries, uniquingKeysWith: +)
            for program in programs { known[program.id] = program }
        }

        func usage(in period: UsagePeriod) throws -> [UsageSubject: Usage] {
            var result: [UsageSubject: Usage] = [:]
            for (key, usage) in saved {
                let matches = switch period {
                case .days(let days): days.contains(key.slot.day)
                case .since(let time): key.slot.start >= time
                }
                if matches { result[key.subject, default: .zero] += usage }
            }
            return result
        }

        func programs() throws -> [Program] { Array(known.values) }
        func networks(in period: UsagePeriod) throws -> [NetworkKind: Traffic] {
            var result: [NetworkKind: Traffic] = [:]
            for (key, usage) in saved where key.subject == .total {
                if case .days(let days) = period, !days.contains(key.slot.day) { continue }
                result[key.network, default: .zero] += usage.traffic
            }
            return result
        }

        func firstDay(in days: Range<DayKey>) throws -> DayKey? {
            saved.keys.filter { $0.subject == .total && days.contains($0.slot.day) }.map(\.slot.day).min()
        }
        func daily(of programs: Set<ProgramID>?, in days: Range<DayKey>) throws -> [DayKey: Traffic] { [:] }
        func hourly(of programs: Set<ProgramID>?, since time: Int64) throws -> [Int64: Traffic] { [:] }
        func records(in days: Range<DayKey>) throws -> [UsageRecord] { [] }
        func compact(now: Int64, today: DayKey, keepDays: Int?) throws { compactions += 1 }

        func down(_ day: String, _ subject: UsageSubject = .total) -> UInt64? {
            let day = DayKey(day)!
            return try? usage(in: .days(day..<day.adding(days: 1)))[subject]?.traffic.down
        }
    }

    private let processes = FakeProcesses()
    private let reader = FakeReader()
    private let store = FakeStore()
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// За две секунды до полуночи UTC.
    private let evening = try! Date("2026-12-25T23:59:58Z", strategy: .iso8601)

    private func sample(
        _ recorder: inout TrafficRecorder, at second: Double, adding bytes: UInt64 = 0, timeZone: TimeZone? = nil
    ) -> TrafficSnapshot {
        reader.down = reader.down.map { $0 + bytes }
        return recorder.sample(
            uptime: second, date: evening.addingTimeInterval(second), timeZone: timeZone ?? utc
        )
    }

    @Test("В полночь счёт за сегодня начинается с нуля, вчерашнее сохраняется")
    func midnight() throws {
        var recorder = TrafficRecorder(reader: reader, store: store)
        _ = sample(&recorder, at: 0)
        #expect(sample(&recorder, at: 1, adding: 100).today.down == 100)
        #expect(sample(&recorder, at: 2, adding: 30).today.down == 30)
        #expect(sample(&recorder, at: 3, adding: 5).today.down == 35)
        try recorder.flush(uptime: 3, date: evening)
        #expect(store.down("2026-12-25") == 100)
        #expect(store.down("2026-12-26") == 35)
    }

    @Test("Смена пояса на западный возвращает прежний день и не теряет его итог")
    func timeZoneChange() {
        var recorder = TrafficRecorder(reader: reader, store: store)
        let west = TimeZone(secondsFromGMT: -5 * 3600)!
        _ = sample(&recorder, at: 0)
        _ = sample(&recorder, at: 1, adding: 100)
        #expect(sample(&recorder, at: 3, adding: 10).today.down == 10)
        #expect(sample(&recorder, at: 4, adding: 1, timeZone: west).today.down == 101)
    }

    @Test("После сна байты попадают в итог, но скорость не скачет")
    func sleep() {
        var recorder = TrafficRecorder(reader: reader, store: store)
        _ = sample(&recorder, at: 0)
        #expect(sample(&recorder, at: 1, adding: 1_000).speed.down == 1_000)
        let woke = sample(&recorder, at: 8 * 3600, adding: 500_000_000)
        #expect(woke.speed == .zero)
        #expect(woke.today.down == 500_000_000)
        #expect(sample(&recorder, at: 8 * 3600 + 2, adding: 1_000).speed.down == 500)
    }

    @Test("Запись раз в 30 секунд")
    func flushInterval() {
        var recorder = TrafficRecorder(reader: reader, store: store)
        for second in 0...59 { _ = sample(&recorder, at: Double(second), adding: 1) }
        #expect(store.writes == 1)
        _ = sample(&recorder, at: 60, adding: 1)
        #expect(store.writes == 2)
    }

    @Test("Если запись не удалась, данные уходят в следующий раз и не удваиваются")
    func failedFlush() throws {
        var recorder = TrafficRecorder(reader: reader, store: store)
        var failures = 0
        recorder.onFlushFailure = { _ in failures += 1 }
        store.error = CocoaError(.fileWriteOutOfSpace)
        for second in 0...30 { _ = sample(&recorder, at: Double(second), adding: 1) }
        #expect(failures == 1)
        store.error = nil
        try recorder.flush(uptime: 31, date: evening)
        try recorder.flush(uptime: 32, date: evening)
        #expect(store.saved.values.reduce(.zero, +).traffic.down == 30)
    }

    @Test("После перезапуска счёт за сегодня продолжается")
    func restart() throws {
        var first = TrafficRecorder(reader: reader, store: store)
        _ = sample(&first, at: 0)
        _ = sample(&first, at: 1, adding: 70)
        try first.flush(uptime: 1, date: evening)
        var second = TrafficRecorder(reader: reader, store: store)
        #expect(sample(&second, at: 1.5, adding: 999).today.down == 70)
    }

    @Test("Пропущенный замер не сбрасывает базу")
    func readFailure() {
        var recorder = TrafficRecorder(reader: reader, store: store)
        _ = sample(&recorder, at: 0)
        let value = reader.down
        reader.down = nil
        #expect(sample(&recorder, at: 1).speed == .zero)
        reader.down = value
        #expect(sample(&recorder, at: 2, adding: 200).speed.down == 100)
    }

    // MARK: - Программы

    private static let internet = FlowPath.physical(interface: "en0", isLocal: false)

    private func delta(
        _ name: String, _ down: UInt64, path: FlowPath = internet, group: String? = nil, isTunnelCarrier: Bool = false
    ) -> ProgramDelta {
        ProgramDelta(
            program: .make(name, group: group, isTunnelCarrier: isTunnelCarrier),
            traffic: [path: Traffic(down: down, up: 0)]
        )
    }

    private func makeRecorder() -> TrafficRecorder {
        var recorder = TrafficRecorder(reader: reader, processes: processes, store: store)
        recorder.isDetailed = true
        processes.next = .noNewData
        _ = sample(&recorder, at: 0)
        return recorder
    }

    @Test("Расход программ: полночь, скорость группы и разница с общим счётчиком")
    func programs() throws {
        var recorder = makeRecorder()
        processes.next = .deltas([delta("app", 60), delta("helper", 30, group: "app")])
        let first = sample(&recorder, at: 1, adding: 100)
        #expect(first.todayReport?.undetermined.down == 10)
        #expect(first.todayReport?.networks == [.wifi: Traffic(down: 100, up: 0)])
        #expect(first.todayReport?.groups.map(\.usage.traffic.down) == [90])
        processes.next = .deltas([delta("app", 40), delta("helper", 10, group: "app")])
        let second = sample(&recorder, at: 2, adding: 55)
        #expect(second.active.map(\.speed.down) == [50])
        #expect(second.todayReport?.groups.map(\.usage.traffic.down) == [50])
        try recorder.flush(uptime: 2, date: evening)
        #expect(store.down("2026-12-25", .program(ProgramID("app"))) == 60)
        #expect(store.down("2026-12-26", .program(ProgramID("app"))) == 40)
    }

    @Test("Трафик через VPN не удваивается, шлюз по частному адресу не считается локальной сетью")
    func vpn() throws {
        var recorder = makeRecorder()
        processes.next = .deltas([
            delta("browser", 80, path: .tunnel),
            delta("nas", 5, path: .physical(interface: "en0", isLocal: true)),
            delta("vpn", 88, path: .physical(interface: "en0", isLocal: true), isTunnelCarrier: true),
        ])
        let report = try #require(sample(&recorder, at: 1, adding: 100).todayReport)
        #expect(report.groups.map(\.group.name) == ["browser", "nas"])
        #expect(report.vpnOverhead.down == 8)
        #expect(report.undetermined.down == 7)
        try recorder.flush(uptime: 1, date: evening)
        let saved = try store.usage(in: .since(0))
        #expect(saved[.program(ProgramID("nas"))]?.local.down == 5)
        #expect(saved[.program(ProgramID("vpn"))]?.local.down == 0)
    }

    @Test("Без nettop общая скорость и объём продолжают работать")
    func nettopUnavailable() {
        var recorder = makeRecorder()
        processes.next = .deltas([delta("app", 1)])
        #expect(sample(&recorder, at: 1, adding: 100).hasProcesses)
        processes.next = .unavailable
        let snapshot = sample(&recorder, at: 2, adding: 200)
        #expect(!snapshot.hasProcesses)
        #expect(snapshot.active.isEmpty)
        #expect(snapshot.speed.down == 200)
        #expect(snapshot.today.down == 200)
    }

    @Test("Один пропущенный опрос не обнуляет скорость, тишина обнуляет")
    func missedReading() {
        var recorder = makeRecorder()
        processes.next = .deltas([delta("app", 10)])
        _ = sample(&recorder, at: 1)
        _ = sample(&recorder, at: 2)
        processes.next = .noNewData
        #expect(sample(&recorder, at: 4).active.count == 1)
        #expect(sample(&recorder, at: 7).active.isEmpty)
    }

    @Test("После перезапуска раскладка за сегодня включает завершённые программы")
    func programsAfterRestart() throws {
        var first = makeRecorder()
        processes.next = .deltas([delta("gone", 70)])
        _ = sample(&first, at: 1, adding: 70)
        try first.flush(uptime: 1, date: evening)
        processes.next = .noNewData
        var second = TrafficRecorder(reader: reader, processes: processes, store: store)
        second.isDetailed = true
        #expect(sample(&second, at: 1.5).todayReport?.groups.map(\.group.name) == ["gone"])
        #expect(store.compactions == 2)
    }

    @Test("Расчётный месяц складывается из базы и сегодняшнего дня")
    func month() throws {
        let network = NetworkKind.wifi
        for (day, bytes) in [("2026-12-09", 1000), ("2026-12-10", 200), ("2026-12-24", 30)] as [(String, UInt64)] {
            let slot = TimeSlot(day: DayKey(day)!, start: 0)
            store.saved[UsageKey(slot: slot, subject: .total, network: network)] =
                Usage(traffic: Traffic(down: bytes, up: 0))
        }
        var recorder = TrafficRecorder(reader: reader, store: store)
        recorder.settings.monthStartDay = 10
        _ = sample(&recorder, at: 0)
        #expect(sample(&recorder, at: 1, adding: 4).month?.traffic.down == 234)
        // Полночь: ещё не записанный вчерашний расход не теряется.
        #expect(sample(&recorder, at: 3, adding: 5).month?.traffic.down == 239)
        try recorder.flush(uptime: 3, date: evening)
        #expect(sample(&recorder, at: 4, adding: 1).month?.traffic.down == 240)
        recorder.settings.monthStartDay = 9
        #expect(sample(&recorder, at: 5).month?.traffic.down == 1240)
        #expect(sample(&recorder, at: 6).month?.firstDay == DayKey("2026-12-09"))
    }

    @Test("Расчётный месяц отдельно считает раздачу с телефона")
    func monthByNetwork() {
        let slot = TimeSlot(day: DayKey("2026-12-20")!, start: 0)
        store.saved[UsageKey(slot: slot, subject: .total, network: .hotspot)] = Usage(traffic: Traffic(down: 50, up: 5))
        var recorder = TrafficRecorder(reader: reader, store: store)
        _ = sample(&recorder, at: 0)
        let month = sample(&recorder, at: 1, adding: 7).month
        #expect(month?.networks == [.hotspot: Traffic(down: 50, up: 5), .wifi: Traffic(down: 7, up: 0)])
        #expect(month?.traffic.total == 62)
    }

    @Test("Впервые вышедшее в сеть приложение сообщается один раз, помощник знакомого — нет")
    func newGroups() throws {
        store.known[ProgramID("old")] = .make("old")
        var recorder = makeRecorder()
        processes.next = .deltas([delta("old", 1), delta("fresh", 1), delta("old-helper", 1, group: "old")])
        #expect(sample(&recorder, at: 1).newGroups.map(\.name) == ["fresh"])
        #expect(sample(&recorder, at: 2).newGroups.isEmpty)
    }

    @Test("Подробности приходят, только пока открыто окно, раскладка для лимитов — раз в 10 секунд")
    func details() {
        var recorder = makeRecorder()
        processes.next = .deltas([delta("app", 10)])
        #expect(processes.isDetailed)
        #expect(sample(&recorder, at: 1).programSpeeds.isEmpty == false)
        #expect(sample(&recorder, at: 2).running.map(\.pid) == [7])
        recorder.isDetailed = false
        #expect(!processes.isDetailed)
        let reports = (3...25).filter { sample(&recorder, at: Double($0)).todayReport != nil }
        #expect(reports == [12, 22])
        #expect(sample(&recorder, at: 26).running.isEmpty)
    }

    @Test("Раскладка за период включает ещё не записанное")
    func periodReport() throws {
        var recorder = makeRecorder()
        processes.next = .deltas([delta("app", 60)])
        _ = sample(&recorder, at: 1, adding: 100)
        let day = DayKey("2026-12-25")!
        #expect(try recorder.report(for: .days(day..<day.adding(days: 1))).total.down == 100)
        try recorder.flush(uptime: 1, date: evening)
        let report = try recorder.report(for: .since(Int64(evening.timeIntervalSince1970) - 3600))
        #expect(report.total.down == 100)
        #expect(report.networks == [.wifi: Traffic(down: 100, up: 0)])
        #expect(report.groups.map(\.usage.traffic.down) == [60])
    }
}
