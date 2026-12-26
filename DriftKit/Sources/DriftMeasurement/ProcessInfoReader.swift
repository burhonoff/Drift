import Darwin

/// Сведения о процессе из ядра. Права root не нужны.
enum ProcessInfoReader {
    /// Микросекунды Unix или `nil`, если процесса нет.
    static func startTime(of pid: Int32) -> Int64? {
        info(of: pid).map {
            let time = $0.kp_proc.p_starttime
            return Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
        }
    }

    static func owner(of pid: Int32) -> uid_t? { info(of: pid)?.kp_eproc.e_ucred.cr_uid }

    private static func info(of pid: Int32) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &info, &length, nil, 0) == 0, length > 0 else { return nil }
        return info
    }

    static func path(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer[..<Int(length)], as: UTF8.self) : nil
    }

    /// Приложение, ради которого работает служебный процесс: например, Safari для сетевого процесса WebKit.
    ///
    /// Функция не описана в SDK, поэтому ищем её во время работы и обходимся без неё, если она пропадёт.
    static func responsiblePID(for pid: Int32) -> Int32? {
        guard let responsibility else { return nil }
        let result = responsibility(pid)
        return result > 0 && result != pid ? result : nil
    }

    private static let responsibility: (@convention(c) (pid_t) -> pid_t)? = {
        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(defaultHandle, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
