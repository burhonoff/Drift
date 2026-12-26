import DriftCore

/// Показания счётчиков одного физического интерфейса.
public struct InterfaceCounters: Equatable, Sendable {
    public let name: String
    /// Системный индекс: меняется, когда адаптер отключили и подключили заново.
    public let index: UInt32
    public let kind: NetworkKind
    public let bytes: Traffic

    public init(name: String, index: UInt32, kind: NetworkKind, bytes: Traffic) {
        self.name = name
        self.index = index
        self.kind = kind
        self.bytes = bytes
    }
}

public protocol InterfaceCountersReading {
    /// `nil`, если система не отдала данные: такой замер надо пропустить, не сбрасывая базу.
    func read() -> [InterfaceCounters]?
}
