import DriftCore
import Foundation
import Testing
@testable import DriftMeasurement

@Suite("Чтение системных счётчиков")
struct SystemCountersReaderTests {
    @Test("Туннели, петля и мосты не попадают в учёт")
    func onlyPhysical() throws {
        let counters = try #require(SystemCountersReader().read())
        #expect(counters.allSatisfy { $0.name.hasPrefix("en") })
        #expect(Set(counters.map(\.name)).count == counters.count)
    }

    @Test("Неизвестные системе интерфейсы не учитываются")
    func unknownInterfaces() throws {
        let classifier = InterfaceClassifier(lookup: { ["en9999": .wifi] })
        #expect(try #require(SystemCountersReader(classifier: classifier).read()).isEmpty)
    }

    @Test("Список интерфейсов запрашивается при изменениях, а не каждую секунду")
    func classifierCaching() {
        var time = 0.0
        var lookups = 0
        let classifier = InterfaceClassifier(retryInterval: 10, now: { time }, lookup: {
            lookups += 1
            return ["en0": .wifi]
        })
        for second in 0..<9 { time = Double(second); _ = classifier.kinds(for: ["en0", "en8"]) }
        #expect(lookups == 1)
        time = 10
        _ = classifier.kinds(for: ["en0", "en8"])
        #expect(lookups == 2)
        _ = classifier.kinds(for: ["en0"])
        #expect(lookups == 3)
        time = 100
        _ = classifier.kinds(for: ["en0"])
        #expect(lookups == 3)
    }
}
