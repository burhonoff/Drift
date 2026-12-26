import Darwin
import DriftCore

/// Завершение процессов. Работает только с процессами текущего пользователя.
public enum ProcessControl {
    /// Тот ли это процесс, что был замечен раньше, и принадлежит ли он пользователю.
    public static func canTerminate(_ process: RunningProcess) -> Bool {
        process.pid > 1 && process.pid != getpid()
            && ProcessInfoReader.startTime(of: process.pid) == process.startTime
            && ProcessInfoReader.owner(of: process.pid) == getuid()
    }

    /// Просит процесс завершиться (SIGTERM): он успевает сохранить данные.
    @discardableResult
    public static func terminate(_ process: RunningProcess) -> Bool {
        // Проверка прямо перед сигналом: за время подтверждения PID мог перейти другому процессу.
        canTerminate(process) && kill(process.pid, SIGTERM) == 0
    }
}
