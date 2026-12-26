import DriftCore
import Foundation
import Testing
@testable import DriftMeasurement

@Suite("CSV, пинг, раздача с телефона")
struct SupportTests {
    @Test("CSV: кавычки, запятые и переводы строк")
    func csv() {
        var csv = CSV(header: ["name", "bytes"])
        csv.append(["Foo, \"Inc\"", "1"])
        csv.append(["a\r\nb", "2"])
        csv.append(["Почта", "3"])
        #expect(csv.text == "\u{FEFF}name,bytes\r\n\"Foo, \"\"Inc\"\"\",1\r\n\"a\r\nb\",2\r\nПочта,3\r\n")
    }

    @Test("ICMP: контрольная сумма и узнавание своего ответа")
    func icmp() {
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let packet = Pinger.echoRequest(token: token)
        var sum = stride(from: 0, to: packet.count, by: 2).reduce(UInt32(0)) {
            $0 + UInt32(packet[$1]) << 8 + UInt32(packet[$1 + 1])
        }
        while sum >> 16 != 0 { sum = sum & 0xffff + sum >> 16 }
        #expect(sum == 0xffff)

        let header: [UInt8] = [0x45] + [UInt8](repeating: 0, count: 19)
        let reply = header + [0] + packet.dropFirst()
        #expect(Pinger.isReply(reply[...], token: token))
        #expect(!Pinger.isReply(reply[...], token: token.reversed()))
        // Собственный запрос — ещё не ответ, обрывок тоже.
        #expect(!Pinger.isReply((header + packet)[...], token: token))
        #expect(!Pinger.isReply(reply.prefix(10), token: token))
        #expect(!Pinger.isReply([], token: token))
    }

    @Test("Раздача с телефона учитывается отдельно от Wi-Fi и кабеля")
    func hotspot() {
        var hotspots: Set<String> = []
        let classifier = InterfaceClassifier(
            lookup: { ["en0": .wifi, "en7": .ethernet] }, hotspots: { hotspots }
        )
        #expect(classifier.kinds(for: ["en0", "en7"]) == ["en0": .wifi, "en7": .ethernet])
        hotspots = ["en0"]
        #expect(classifier.kinds(for: ["en0", "en7"]) == ["en0": .hotspot, "en7": .ethernet])
        hotspots = []
        #expect(classifier.kinds(for: ["en0", "en7"])["en0"] == .wifi)
    }

    @Test("Завершается только свой процесс с тем же временем запуска")
    func processControl() throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let start = try #require(ProcessInfoReader.startTime(of: child.processIdentifier))
        let program = ProgramID("sleep")
        #expect(!ProcessControl.terminate(RunningProcess(pid: child.processIdentifier, startTime: start - 1, program: program)))
        #expect(!ProcessControl.canTerminate(RunningProcess(
            pid: 1, startTime: ProcessInfoReader.startTime(of: 1) ?? 0, program: program
        )))
        #expect(child.isRunning)
        #expect(ProcessControl.terminate(RunningProcess(pid: child.processIdentifier, startTime: start, program: program)))
        child.waitUntilExit()
        #expect(child.terminationReason == .uncaughtSignal)
    }
}
