import DriftCore

/// По какому пути идёт соединение.
public enum FlowPath: Hashable, Sendable {
    /// Wi-Fi или кабель. `isLocal` — собеседник в той же локальной сети.
    case physical(interface: String, isLocal: Bool)
    /// Внутри VPN-туннеля.
    case tunnel
    /// Прямая связь между устройствами (AirDrop и подобное). Общий счётчик её тоже не считает.
    case ignored
    /// `nettop` не назвал интерфейс.
    case unknown
}

/// Соединение. Адреса не сохраняются: от них остаётся только хеш, чтобы узнать соединение в следующем замере.
public struct NettopFlow: Equatable, Sendable {
    public let id: Int
    public let path: FlowPath
    public let bytes: Traffic

    public init(id: Int, path: FlowPath, bytes: Traffic) {
        self.id = id
        self.path = path
        self.bytes = bytes
    }
}

public struct NettopProcess: Equatable, Sendable {
    public let pid: Int32
    /// Не длиннее 15 символов: так имя обрезает сам `nettop`.
    public let name: String
    /// Растёт всё время работы процесса, включая уже закрытые соединения.
    public let bytes: Traffic
    /// Открытые соединения, по которым что-то передано.
    public var flows: [NettopFlow]

    public init(pid: Int32, name: String, bytes: Traffic, flows: [NettopFlow] = []) {
        self.pid = pid
        self.name = name
        self.bytes = bytes
        self.flows = flows
    }
}

/// Один замер: все процессы, которых видит `nettop`.
public typealias NettopSample = [NettopProcess]
