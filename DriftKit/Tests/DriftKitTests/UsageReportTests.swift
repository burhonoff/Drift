import DriftCore
import Foundation
import Testing

@Suite("Раскладка по программам")
struct UsageReportTests {
    @Test("VPN не удваивает расход, остаток виден отдельной строкой")
    func vpn() {
        let report = UsageReport(total: Traffic(down: 110, up: 0), programs: [
            .make("browser", down: 80, tunneled: 80),
            .make("direct", down: 10),
            .make("vpn", down: 86, isTunnelCarrier: true),
        ])
        #expect(report.groups.map(\.group.name) == ["browser", "direct"])
        #expect(report.vpnOverhead.down == 6)
        #expect(report.undetermined.down == 14)
        #expect(report.excess.isZero)
    }

    @Test("Если программы насчитали больше общего счётчика, это не скрывается")
    func excess() {
        let report = UsageReport(total: Traffic(down: 50, up: 0), programs: [.make("a", down: 60)])
        #expect(report.undetermined.isZero)
        #expect(report.excess.down == 10)
        #expect(report.groups.first?.usage.traffic.down == 60)
    }

    @Test("Помощники складываются в группу, группы идут по убыванию")
    func grouping() {
        let report = UsageReport(total: .zero, programs: [
            .make("single", down: 50),
            .make("app", down: 10),
            .make("helper-1", group: "app", down: 20),
            .make("helper-2", group: "app", down: 30),
        ])
        #expect(report.groups.map(\.group.name) == ["app", "single"])
        #expect(report.groups[0].usage.traffic.down == 60)
        #expect(report.groups[0].members.map(\.program.name) == ["helper-2", "helper-1", "app"])
    }

    @Test("Отрезок времени: границы пяти минут и время до 1970 года")
    func slots() {
        let utc = TimeZone(secondsFromGMT: 0)!
        #expect(TimeSlot(date: Date(timeIntervalSince1970: 899.9), timeZone: utc).start == 600)
        #expect(TimeSlot(date: Date(timeIntervalSince1970: 900), timeZone: utc).start == 900)
        #expect(TimeSlot.start(of: -1, length: 300) == -300)
    }
}

extension Program {
    static func make(_ name: String, group: String? = nil, isTunnelCarrier: Bool = false) -> Program {
        Program(
            id: ProgramID(name), name: name, path: "/\(name)", bundleID: nil,
            group: ProgramGroup(id: ProgramID(group ?? name), name: group ?? name, path: nil),
            kind: .app, isTunnelCarrier: isTunnelCarrier
        )
    }
}

extension ProgramUsage {
    static func make(
        _ name: String, group: String? = nil, down: UInt64, tunneled: UInt64 = 0, isTunnelCarrier: Bool = false
    ) -> ProgramUsage {
        ProgramUsage(
            program: .make(name, group: group, isTunnelCarrier: isTunnelCarrier),
            usage: Usage(traffic: Traffic(down: down, up: 0), tunneled: Traffic(down: tunneled, up: 0))
        )
    }
}
