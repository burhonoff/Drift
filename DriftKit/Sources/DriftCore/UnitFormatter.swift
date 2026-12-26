import Foundation

/// В чём показывать скорость: в байтах (MB/s) или битах (Mbit/s).
public enum SpeedUnit: String, CaseIterable, Sendable {
    case bytes
    case bits
}

public enum UnitLanguage: Sendable {
    case english
    case russian
}

/// Форматирует скорость и объём. Приставки десятичные (1 МБ = 1 000 000 Б), как в самой macOS.
///
/// В числе не больше трёх значащих цифр, поэтому длина строки ограничена
/// и ширину в строке меню можно зафиксировать заранее.
public struct UnitFormatter: Equatable, Sendable {
    public let language: UnitLanguage
    public let speedUnit: SpeedUnit

    public init(language: UnitLanguage, speedUnit: SpeedUnit = .bytes) {
        self.language = language
        self.speedUnit = speedUnit
    }

    public func speed(_ bytesPerSecond: Double) -> String {
        let value = speedUnit == .bits ? bytesPerSecond * 8 : bytesPerSecond
        return scaled(value, units: speedLabels)
    }

    /// Скорость отдельного процесса: слабый трафик не выглядит как нулевой.
    public func processSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        let value = speedUnit == .bits ? bytesPerSecond * 8 : bytesPerSecond
        return value < 500 ? "<\u{00A0}1\u{00A0}\(speedLabels[0])" : speed(bytesPerSecond)
    }

    /// Доля в процентах. Системный формат не подходит: при русском языке и регионе США он ставит точку.
    public func percent(_ fraction: Double, decimals: Int = 0) -> String {
        let value = fraction.isFinite ? max(fraction, 0) * 100 : 0
        let number = localized(String(format: "%.\(decimals)f", value))
        return language == .russian ? "\(number)\u{00A0}%" : "\(number)%"
    }

    public func size(_ bytes: UInt64) -> String {
        scaled(Double(bytes), units: sizeLabels)
    }

    /// Самые широкие строки, которые может вернуть `speed`: по ним считается ширина.
    public var widestSpeeds: [String] { widest(speedLabels) }
    public var widestSizes: [String] { widest(sizeLabels) }

    private func widest(_ units: [String]) -> [String] {
        units.flatMap { ["888\u{00A0}\($0)", "88\(separator)8\u{00A0}\($0)"] }
    }

    private var separator: String { language == .russian ? "," : "." }

    /// Начинаем с килобайтов: отдельные байты в строке меню только мельтешат.
    private var speedLabels: [String] {
        switch (language, speedUnit) {
        case (.english, .bytes): ["KB/s", "MB/s", "GB/s"]
        case (.english, .bits): ["Kbit/s", "Mbit/s", "Gbit/s"]
        case (.russian, .bytes): ["КБ/с", "МБ/с", "ГБ/с"]
        case (.russian, .bits): ["Кбит/с", "Мбит/с", "Гбит/с"]
        }
    }

    private var sizeLabels: [String] {
        switch language {
        case .english: ["KB", "MB", "GB", "TB", "PB"]
        case .russian: ["КБ", "МБ", "ГБ", "ТБ", "ПБ"]
        }
    }

    private func scaled(_ value: Double, units: [String]) -> String {
        var scaled = (value.isFinite ? max(value, 0) : 0) / 1000
        var index = 0
        // Порог 999.5, а не 1000: иначе 999,9 КБ округлилось бы до «1000 КБ».
        while scaled >= 999.5, index < units.count - 1 {
            scaled /= 1000
            index += 1
        }
        let decimals: Int
        if index == 0 {
            decimals = 0
        } else if scaled < 9.995 {
            decimals = 2
        } else if scaled < 99.95 {
            decimals = 1
        } else {
            decimals = 0
        }
        return "\(localized(String(format: "%.\(decimals)f", scaled)))\u{00A0}\(units[index])"
    }

    private func localized(_ number: String) -> String {
        language == .russian ? number.replacingOccurrences(of: ".", with: ",") : number
    }
}
