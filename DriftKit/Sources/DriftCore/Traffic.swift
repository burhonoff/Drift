/// Объём трафика в байтах: скачано и отдано.
public struct Traffic: Equatable, Sendable {
    public var down: UInt64
    public var up: UInt64

    public init(down: UInt64 = 0, up: UInt64 = 0) {
        self.down = down
        self.up = up
    }

    public static let zero = Traffic()

    public var total: UInt64 { down &+ up }
    public var isZero: Bool { down == 0 && up == 0 }

    public static func + (lhs: Traffic, rhs: Traffic) -> Traffic {
        Traffic(down: lhs.down &+ rhs.down, up: lhs.up &+ rhs.up)
    }

    public static func += (lhs: inout Traffic, rhs: Traffic) { lhs = lhs + rhs }

    /// Разность, которая не опускается ниже нуля (по каждому направлению отдельно).
    public func subtractingClamped(_ other: Traffic) -> Traffic {
        Traffic(
            down: down > other.down ? down - other.down : 0,
            up: up > other.up ? up - other.up : 0
        )
    }
}

/// Мгновенная скорость в байтах в секунду.
public struct Speed: Equatable, Sendable {
    public var down: Double
    public var up: Double

    public init(down: Double = 0, up: Double = 0) {
        self.down = down
        self.up = up
    }

    public static let zero = Speed()

    public var total: Double { down + up }
}

/// Тип сети, к которому относится трафик. `rawValue` хранится в базе, менять нельзя.
public enum NetworkKind: String, CaseIterable, Sendable {
    case wifi
    case ethernet
    case hotspot
}
