import DriftCore
import Testing

@Suite("Форматирование единиц")
struct UnitFormatterTests {
    private let english = UnitFormatter(language: .english)
    private let russian = UnitFormatter(language: .russian)

    @Test("Скорость в байтах", arguments: [
        (0.0, "0 KB/s"), (499, "0 KB/s"), (1_500, "2 KB/s"), (999_400, "999 KB/s"),
        (999_600, "1.00 MB/s"), (1_234_000, "1.23 MB/s"), (9_996_000, "10.0 MB/s"),
        (12_340_000, "12.3 MB/s"), (99_960_000, "100 MB/s"), (1_250_000_000, "1.25 GB/s"),
        (-5, "0 KB/s"), (.nan, "0 KB/s"),
    ])
    func bytesPerSecond(value: Double, expected: String) {
        #expect(plain(english.speed(value)) == expected)
    }

    @Test("Скорость в битах в восемь раз больше")
    func bits() {
        let formatter = UnitFormatter(language: .english, speedUnit: .bits)
        #expect(plain(formatter.speed(12_500_000)) == "100 Mbit/s")
        #expect(plain(UnitFormatter(language: .russian, speedUnit: .bits).speed(125_000)) == "1,00 Мбит/с")
    }

    @Test("Русские единицы и запятая")
    func russianUnits() {
        #expect(plain(russian.speed(1_234_000)) == "1,23 МБ/с")
        #expect(plain(russian.size(46_100_646_755)) == "46,1 ГБ")
    }

    @Test("Слабый трафик процесса не выглядит нулевым")
    func processSpeed() {
        #expect(plain(russian.processSpeed(0)) == "—")
        #expect(plain(russian.processSpeed(120)) == "< 1 КБ/с")
        #expect(plain(russian.processSpeed(6_000)) == "6 КБ/с")
    }

    @Test("Проценты с тем же разделителем, что и объёмы")
    func percent() {
        #expect(plain(russian.percent(0.5784, decimals: 1)) == "57,8 %")
        #expect(plain(english.percent(0.5784, decimals: 1)) == "57.8%")
        #expect(plain(russian.percent(0.53)) == "53 %")
        #expect(plain(english.percent(.nan)) == "0%")
    }

    @Test("Объём", arguments: [
        (UInt64(0), "0 KB"), (4_294_967_296, "4.29 GB"), (999_960_000_000, "1.00 TB"), (.max, "18447 PB"),
    ])
    func size(value: UInt64, expected: String) {
        #expect(plain(english.size(value)) == expected)
    }

    @Test("Строка никогда не длиннее той, по которой считается ширина")
    func widthIsBounded() {
        let limit = english.widestSpeeds.map(\.count).max()!
        var value = 1.0
        while value < 9e11 {
            #expect(english.speed(value).count <= limit)
            value *= 1.07
        }
    }

    /// В тестах обычный пробел вместо неразрывного, чтобы ожидания читались.
    private func plain(_ string: String) -> String {
        String(string.map { $0 == "\u{00A0}" ? " " : $0 })
    }
}
