import DriftCore
import Foundation
import SQLite3
import Testing
@testable import DriftStorage

@Suite("Хранение")
struct TrafficStoreTests {
    private let day = DayKey(year: 2026, month: 12, day: 25)
    /// 2026-12-25 12:00 UTC.
    private let noon: Int64 = 1_798_200_000
    private let hour: Int64 = 3600

    private func usage(_ down: UInt64, up: UInt64 = 0) -> Usage { Usage(traffic: Traffic(down: down, up: up)) }

    private func key(
        _ day: DayKey, _ start: Int64, _ subject: UsageSubject = .total, _ network: NetworkKind = .wifi
    ) -> UsageKey {
        UsageKey(slot: TimeSlot(day: day, start: start), subject: subject, network: network)
    }

    private func total(_ store: TrafficStore, _ days: Range<DayKey>) throws -> Traffic? {
        try store.usage(in: .days(days))[.total]?.traffic
    }

    private func withTemporaryFile(_ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "history.sqlite").path(percentEncoded: false))
    }

    @Test("Повторная запись прибавляется, сети и программы хранятся отдельно")
    func accumulates() throws {
        let store = try TrafficStore.inMemory()
        let app = Program.make("app")
        let split = Usage(
            traffic: Traffic(down: 10, up: 2), local: Traffic(down: 3, up: 1), tunneled: Traffic(down: 4, up: 1)
        )
        for _ in 0..<2 {
            try store.add([
                key(day, noon): usage(10, up: 1),
                key(day, noon, .total, .ethernet): usage(5, up: 5),
                key(day, noon, .program(app.id)): split,
            ], programs: [app], at: noon)
        }
        #expect(try store.usage(in: .days(day..<day.adding(days: 1))) == [
            .total: usage(30, up: 12), .program(app.id): split + split,
        ])
        #expect(try store.programs() == [app])
        #expect(try store.networks(in: .since(noon)) == [
            .wifi: Traffic(down: 20, up: 2), .ethernet: Traffic(down: 10, up: 10),
        ])
    }

    @Test("Конец периода не включается")
    func halfOpenRange() throws {
        let store = try TrafficStore.inMemory()
        for offset in -1...1 {
            try store.add([key(day.adding(days: offset), noon + Int64(offset) * 24 * hour): usage(1)], programs: [], at: noon)
        }
        #expect(try total(store, day..<day.adding(days: 1))?.down == 1)
        #expect(try total(store, day.adding(days: -1)..<day.adding(days: 2))?.down == 3)
    }

    @Test("Период «последний час»")
    func lastHour() throws {
        let store = try TrafficStore.inMemory()
        try store.add([
            key(day, noon - hour - 300): usage(100), key(day, noon - hour): usage(10), key(day, noon): usage(1),
        ], programs: [], at: noon)
        #expect(try store.usage(in: .since(noon - hour + 20))[.total]?.traffic.down == 11)
    }

    @Test("Данные переживают повторное открытие, объёмы больше 4 ГБ не обрезаются")
    func persists() throws {
        try withTemporaryFile { path in
            let app = Program.make("app", group: "main", isTunnelCarrier: true)
            try TrafficStore(path: path).add([
                key(day, noon): usage(46_000_000_000, up: 3), key(day, noon, .program(app.id)): usage(7),
            ], programs: [app], at: noon)
            let reopened = try TrafficStore(path: path)
            // Программу не передаём заново: её номер берётся из базы.
            try reopened.add([key(day, noon, .program(app.id)): usage(1)], programs: [], at: noon)
            #expect(try reopened.usage(in: .days(day..<day.adding(days: 1))) == [
                .total: usage(46_000_000_000, up: 3), .program(app.id): usage(8),
            ])
            #expect(try reopened.programs() == [app])
        }
    }

    @Test("Сворачивание до часов и дней не меняет суммы и повторяется без вреда")
    func compaction() throws {
        let store = try TrafficStore.inMemory()
        let app = Program.make("app")
        var expected: UInt64 = 0
        for offset in 0..<40 {
            let day = day.adding(days: -offset)
            for step in 0..<24 {
                let start = noon - Int64(offset) * 24 * hour - Int64(step) * 300
                expected += 1
                try store.add([key(day, start): usage(1), key(day, start, .program(app.id)): usage(2)],
                              programs: [app], at: noon)
            }
        }
        let period = day.adding(days: -60)..<day.adding(days: 1)
        for _ in 0..<2 {
            try store.compact(now: noon, today: day, keepDays: nil)
            #expect(try total(store, period)?.down == expected)
            #expect(try store.usage(in: .days(period))[.program(app.id)]?.traffic.down == expected * 2)
        }
        let old = day.adding(days: -39)
        #expect(try total(store, old..<old.adding(days: 1))?.down == 24)
        // Свежие отрезки остались подробными.
        #expect(try store.usage(in: .since(noon - 600))[.total]?.traffic.down == 3)
        let rows = try store.rowCounts()
        #expect(rows[86400] == Int64(16))
        #expect(rows[300].map { $0 <= 2 * 24 * 3 } == true)
    }

    @Test("Срок хранения удаляет только старые дни")
    func retention() throws {
        let store = try TrafficStore.inMemory()
        for offset in [0, 30, 31, 400] {
            try store.add([key(day.adding(days: -offset), noon - Int64(offset) * 24 * hour): usage(1)],
                          programs: [], at: noon)
        }
        let period = day.adding(days: -500)..<day.adding(days: 1)
        try store.compact(now: noon, today: day, keepDays: 30)
        #expect(try total(store, period)?.down == 2)
    }

    @Test("История программы по дням и часам складывает помощников, часы переживают сворачивание")
    func programHistory() throws {
        let store = try TrafficStore.inMemory()
        let (app, helper, other) = (Program.make("app"), Program.make("helper", group: "app"), Program.make("other"))
        let yesterday = day.adding(days: -3)
        try store.add([
            key(day, noon, .program(app.id)): usage(1),
            key(day, noon + 300, .program(helper.id)): usage(2),
            key(day, noon, .program(other.id)): usage(100),
            key(yesterday, noon - 72 * hour, .program(app.id)): usage(10),
        ], programs: [app, helper, other], at: noon)
        try store.compact(now: noon, today: day, keepDays: nil)
        let ids: Set = [app.id, helper.id]
        #expect(try store.daily(of: ids, in: yesterday..<day.adding(days: 1)) == [
            yesterday: Traffic(down: 10, up: 0), day: Traffic(down: 3, up: 0),
        ])
        #expect(try store.hourly(of: ids, since: noon - 100 * hour) == [
            noon - 72 * hour: Traffic(down: 10, up: 0), noon: Traffic(down: 3, up: 0),
        ])
        #expect(try store.hourly(of: [ProgramID("?")], since: 0).isEmpty)
    }

    @Test("Общий график: весь трафик по дням и часам, без программ")
    func totalHistory() throws {
        let store = try TrafficStore.inMemory()
        let yesterday = day.adding(days: -1)
        let app = Program.make("app")
        try store.add([
            key(yesterday, noon - 86400): usage(10), key(day, noon): usage(5), key(day, noon, .total, .hotspot): usage(3),
            key(day, noon, .program(app.id)): usage(4),
        ], programs: [app], at: noon)
        let days = yesterday.adding(days: -5)..<day.adding(days: 1)
        #expect(try store.daily(of: nil, in: days) == [
            yesterday: Traffic(down: 10, up: 0), day: Traffic(down: 8, up: 0),
        ])
        #expect(try store.hourly(of: nil, since: noon) == [noon: Traffic(down: 8, up: 0)])
        #expect(try store.firstDay(in: days) == yesterday)
        #expect(try store.firstDay(in: day.adding(days: 1)..<day.adding(days: 9)) == nil)
    }

    @Test("Экспорт: общий счётчик и программы по дням и сетям")
    func records() throws {
        let store = try TrafficStore.inMemory()
        let app = Program.make("app")
        try store.add([
            key(day, noon): usage(5), key(day, noon + 300): usage(5), key(day, noon, .total, .hotspot): usage(3),
            key(day, noon, .program(app.id)): usage(4),
        ], programs: [app], at: noon)
        #expect(try store.records(in: day..<day.adding(days: 1)) == [
            UsageRecord(day: day, program: nil, network: .wifi, usage: usage(10)),
            UsageRecord(day: day, program: nil, network: .hotspot, usage: usage(3)),
            UsageRecord(day: day, program: app, network: .wifi, usage: usage(4)),
        ])
    }

    @Test("Запись с неизвестной программой отменяется целиком")
    func atomicity() throws {
        let store = try TrafficStore.inMemory()
        let app = Program.make("app")
        #expect(throws: DatabaseError.self) {
            try store.add([key(day, noon): usage(1), key(day, noon, .program(ProgramID("?"))): usage(1)],
                          programs: [app], at: noon)
        }
        #expect(try store.usage(in: .days(day..<day.adding(days: 1))).isEmpty)
        #expect(try store.programs().isEmpty)
        try store.add([key(day, noon, .program(app.id)): usage(1)], programs: [app], at: noon)
        #expect(try store.usage(in: .days(day..<day.adding(days: 1))).count == 1)
    }

    @Test("База первой версии переносится без потерь")
    func migration() throws {
        try withTemporaryFile { path in
            var handle: OpaquePointer?
            #expect(sqlite3_open(path, &handle) == SQLITE_OK)
            #expect(sqlite3_exec(handle, """
                CREATE TABLE traffic (day TEXT NOT NULL, network TEXT NOT NULL, down INTEGER NOT NULL DEFAULT 0,
                    up INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (day, network)) WITHOUT ROWID;
                INSERT INTO traffic VALUES ('2026-12-25', 'wifi', 743817495, 28545258);
                PRAGMA user_version = 1;
                """, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(handle)
            let store = try TrafficStore(path: path)
            try store.add([key(day, noon): usage(5)], programs: [], at: noon)
            #expect(try total(store, day..<day.adding(days: 1)) == Traffic(down: 743_817_500, up: 28_545_258))
        }
    }

    @Test("Базу более новой версии не трогаем")
    func newerVersion() throws {
        try withTemporaryFile { path in
            var handle: OpaquePointer?
            sqlite3_open(path, &handle)
            sqlite3_exec(handle, "PRAGMA user_version = 99", nil, nil, nil)
            sqlite3_close(handle)
            #expect(throws: DatabaseError.self) { try TrafficStore(path: path) }
        }
    }
}
