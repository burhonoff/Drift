import DriftCore
import DriftMeasurement
import Foundation
import Testing

/// Настоящий вывод `nettop` с VPN (macOS 27.3). Адреса заменены на учебные.
enum Fixture {
    static func nettop(_ name: String) throws -> [UInt8] {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
        return Array(try Data(contentsOf: folder.appending(path: "Fixtures/\(name).txt")))
    }
}

@Suite("Разбор вывода nettop")
struct NettopParserTests {
    private static let header = ",interface,state,bytes_in,bytes_out,\n"

    private func parse(_ text: String) -> [NettopSample] {
        var parser = NettopParser()
        parser.feed(text.utf8)
        parser.feed(Self.header.utf8)
        return parser.takeSamples(isIdle: false)
    }

    @Test("Сохранённый вывод: процессы, объёмы и пути соединений")
    func fixture() throws {
        var parser = NettopParser()
        parser.feed(try Fixture.nettop("nettop-vpn"))
        let samples = parser.takeSamples(isIdle: true)
        #expect(samples.map(\.count) == [7, 8, 8])

        let last = try #require(samples.last)
        let chrome = try #require(last.first { $0.pid == 5151 })
        #expect(chrome.name == "Google Chrome H")
        #expect(chrome.bytes == Traffic(down: 2_762_714, up: 206_482))
        // Обычные соединения идут в туннель, mDNS остаётся в локальной сети или не учитывается.
        #expect(chrome.flows.filter { $0.path == .tunnel }.count == 7)
        #expect(chrome.flows.filter { $0.path == .physical(interface: "en0", isLocal: true) }.count == 2)

        let vpn = try #require(last.first { $0.pid == 703 })
        #expect(vpn.flows.map(\.path) == [.physical(interface: "en0", isLocal: true)])
        #expect(last.first { $0.name == "AirPlay Receive" }?.flows.isEmpty == true)
        // Связь между устройствами Apple через utun — не VPN.
        #expect(last.first { $0.name == "identityservice" }?.flows.allSatisfy { $0.path == .ignored } == true)
    }

    @Test("Результат не зависит от того, как вывод порезан на куски", arguments: [1, 7, 64, 1000])
    func chunks(size: Int) throws {
        let bytes = try Fixture.nettop("nettop-vpn")
        var whole = NettopParser()
        whole.feed(bytes)
        var parts = NettopParser()
        var samples: [NettopSample] = []
        for start in stride(from: 0, to: bytes.count, by: size) {
            parts.feed(bytes[start..<min(start + size, bytes.count)])
            samples += parts.takeSamples(isIdle: false)
        }
        samples += parts.takeSamples(isIdle: true)
        #expect(samples == whole.takeSamples(isIdle: true))
    }

    @Test("Точки, пробелы и запятые в имени, перевод строки терминала")
    func names() {
        let samples = parse(Self.header + "com.apple.WebKi.12,,,5,6,\r\nFoo, Inc. app.7,,,1,2,\r\n")
        #expect(samples == [[
            NettopProcess(pid: 12, name: "com.apple.WebKi", bytes: Traffic(down: 5, up: 6)),
            NettopProcess(pid: 7, name: "Foo, Inc. app", bytes: Traffic(down: 1, up: 2)),
        ]])
    }

    @Test("Мусор и строки до первого заголовка пропускаются")
    func garbage() {
        let long = String(repeating: "x", count: 10_000)
        let samples = parse("""
            early.1,,,9,9,
            \(Self.header)nettop: error
            nopid,,,1,1,
            bad.2,,,-5,1,
            huge.3,,,99999999999999999999999,1,
            \(long)
            good.4,,,1,1,

            """)
        #expect(samples.map { $0.map(\.name) } == [["good"]])
    }

    @Test("Первый замер принимается только целиком, следующие — как только вывод затих")
    func idle() {
        var parser = NettopParser()
        parser.feed((Self.header + "a.1,,,1,1,\n").utf8)
        #expect(parser.takeSamples(isIdle: true).isEmpty)
        parser.feed((Self.header + "a.1,,,2,2,\n").utf8)
        #expect(parser.takeSamples(isIdle: true).map { $0[0].bytes.down } == [1, 2])
        parser.feed((Self.header + "a.1,,,3,").utf8)
        #expect(parser.takeSamples(isIdle: true).isEmpty)
        parser.feed("3,\n".utf8)
        #expect(parser.takeSamples(isIdle: true).map { $0[0].bytes.down } == [3])
    }

    @Test("Локальный адрес или интернет", arguments: [
        ("tcp4 10.0.0.2:5<->192.168.1.7:445", "en0", FlowPath.physical(interface: "en0", isLocal: true)),
        ("tcp4 10.0.0.2:5<->172.32.0.1:443", "en0", .physical(interface: "en0", isLocal: false)),
        ("tcp4 10.0.0.2:5<->203.0.113.9:443", "en7", .physical(interface: "en7", isLocal: false)),
        ("tcp6 2001:db8::1.5<->2001:db8::2.443", "en0", .physical(interface: "en0", isLocal: false)),
        ("tcp6 fe80::1%en0.5<->fe80::2%en0.443", "en0", .physical(interface: "en0", isLocal: true)),
        ("udp4 *:5353<->*:*", "en0", .physical(interface: "en0", isLocal: true)),
        ("udp4 *:51820<->*:*", "en0", .physical(interface: "en0", isLocal: false)),
        ("tcp4 10.0.0.2:5<->10.1.2.3:443", "utun5", .tunnel),
        ("tcp4 10.0.0.2:5<->203.0.113.9:443", "ipsec0", .tunnel),
        ("tcp6 fe80::1%awdl0.5<->fe80::2%awdl0.6", "awdl0", .ignored),
        ("udp4 10.0.0.2:5<->203.0.113.9:443", "", .unknown),
    ])
    func paths(endpoints: String, interface: String, expected: FlowPath) {
        let samples = parse(Self.header + "a.1,,,1,1,\n\(endpoints),\(interface),Established,1,1,\n")
        #expect(samples.first?.first?.flows.first?.path == expected)
    }
}
