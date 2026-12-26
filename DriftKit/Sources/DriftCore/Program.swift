/// Устойчивое имя программы в истории: bundle ID или путь к файлу. PID для этого не годится, он меняется.
public struct ProgramID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }
}

/// Для фильтра «приложения / системные / все». `rawValue` хранится в базе, менять нельзя.
public enum ProgramKind: String, Sendable {
    case app
    case system
    /// Сторонние утилиты и демоны вне `.app`.
    case tool
}

/// Приложение, под которым собраны его вспомогательные процессы.
public struct ProgramGroup: Hashable, Sendable {
    public let id: ProgramID
    public let name: String
    /// Путь к `.app` или к исполняемому файлу. `nil`, если процесс завершился раньше, чем мы его узнали.
    public let path: String?

    public init(id: ProgramID, name: String, path: String?) {
        self.id = id
        self.name = name
        self.path = path
    }
}

/// Программа, которая пользовалась сетью.
public struct Program: Hashable, Sendable {
    public let id: ProgramID
    public let name: String
    public let path: String?
    public let bundleID: String?
    public let group: ProgramGroup
    public let kind: ProgramKind
    /// Переносит через физическую сеть трафик других программ (VPN-клиент).
    /// Прибавлять его к приложениям нельзя: одни и те же байты посчитались бы дважды.
    public let isTunnelCarrier: Bool

    public init(
        id: ProgramID, name: String, path: String?, bundleID: String?,
        group: ProgramGroup, kind: ProgramKind, isTunnelCarrier: Bool
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.bundleID = bundleID
        self.group = group
        self.kind = kind
        self.isTunnelCarrier = isTunnelCarrier
    }
}
