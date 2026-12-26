/// Работающий процесс, у которого есть или были соединения.
public struct RunningProcess: Hashable, Sendable {
    public let pid: Int32
    /// Микросекунды Unix. Вместе с PID однозначно определяет процесс: сам PID система выдаёт повторно.
    public let startTime: Int64
    public let program: ProgramID

    public init(pid: Int32, startTime: Int64, program: ProgramID) {
        self.pid = pid
        self.startTime = startTime
        self.program = program
    }
}
