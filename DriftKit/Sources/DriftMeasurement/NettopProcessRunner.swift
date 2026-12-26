import Darwin
import Foundation
import os

/// Один запущенный `nettop`.
///
/// Способ запуска подобран опытом (macOS 27.3):
/// - Вывод идёт в псевдотерминал. В обычный канал `nettop` пишет пачками раз в 15–20 секунд.
/// - Ввод — тот же терминал. С закрытым вводом или `/dev/null` он занимает целое ядро процессора.
/// - Терминал делается управляющим: если Drift аварийно завершится, система пошлёт `nettop` SIGHUP.
///   Без этого он остался бы работать без хозяина и занимал ядро.
///   Открыть терминал после создания сеанса умеет `sh`, который тут же заменяет себя на `nettop`.
///
/// Читать надо сразу по мере поступления: буфер терминала меньше одного замера, и пока он полон,
/// `nettop` стоит и отстаёт. Поэтому чтение идёт на своей очереди, а `read()` забирает накопленное.
final class NettopProcessRunner {
    /// Байты, пришедшие после прошлого чтения.
    struct Output {
        let bytes: [UInt8]
        let isClosed: Bool
    }

    static let executable = "/usr/bin/nettop"
    private static let arguments = [
        "-x", "-n",
        // Без ограничения числа замеров.
        "-L", "0",
        // Всё, кроме внутренних соединений компьютера. «undefined» нужен для VPN.
        "-t", "wifi", "-t", "wired", "-t", "undefined",
        "-J", "interface,state,bytes_in,bytes_out",
    ]

    /// Если `read()` долго не вызывают, память не должна расти без предела: чтение прекращается,
    /// и `nettop` будет запущен заново.
    private static let maximumUnread = 4 * 1024 * 1024

    private let pid: pid_t
    private let source: DispatchSourceRead
    private let unread = OSAllocatedUnfairLock(initialState: [UInt8]())
    private var hasExited = false

    /// - Parameter interval: секунды между замерами.
    init?(interval: Int) {
        guard access(Self.executable, X_OK) == 0 else { return nil }
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { return nil }
        guard grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master),
              fcntl(master, F_SETFL, O_NONBLOCK) == 0, fcntl(master, F_SETFD, FD_CLOEXEC) == 0,
              let pid = Self.spawn(terminal: String(cString: name), interval: interval)
        else {
            close(master)
            return nil
        }
        self.pid = pid
        source = DispatchSource.makeReadSource(
            fileDescriptor: master, queue: DispatchQueue(label: "drift.nettop", qos: .utility)
        )
        source.setEventHandler { [unread, source] in
            let chunk = [UInt8](unsafeUninitializedCapacity: 16 * 1024) { buffer, count in
                count = max(Darwin.read(master, buffer.baseAddress, buffer.count), 0)
            }
            let isOverflowing = unread.withLock { bytes in
                bytes += chunk
                return bytes.count > Self.maximumUnread
            }
            // Пустое чтение после события означает конец вывода.
            if chunk.isEmpty || isOverflowing { source.cancel() }
        }
        source.setCancelHandler { close(master) }
        source.activate()
    }

    deinit {
        if !hasExited {
            // Ещё не забран через waitpid, значит, его PID не мог достаться другому процессу.
            kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        }
        source.cancel()
    }

    /// Не блокирует.
    func read() -> Output {
        // Проверяем завершение до чтения, чтобы забрать всё, что процесс успел вывести.
        var status: Int32 = 0
        if !hasExited, waitpid(pid, &status, WNOHANG) == pid { hasExited = true }
        let bytes = unread.withLock { bytes in
            defer { bytes.removeAll(keepingCapacity: true) }
            return bytes
        }
        return Output(bytes: bytes, isClosed: hasExited || source.isCancelled)
    }

    private static func spawn(terminal: String, interval: Int) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        for descriptor in Int32(0)...2 {
            posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0)
        }
        // Drift игнорирует SIGTERM и SIGINT (см. AppDelegate); nettop это наследовать не должен.
        var signals = sigset_t()
        sigfillset(&signals)
        posix_spawnattr_setsigdefault(&attributes, &signals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        ))

        let script = #"t=$1; shift; exec \#(executable) "$@" <>"$t" >&0"#
        let arguments = ["sh", "-c", script, "sh", terminal] + Self.arguments + ["-s", String(interval)]
        // Имена процессов в UTF-8, остальное окружение nettop не нужно.
        let environment = ["PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"]
        var pid: pid_t = 0
        let status = withCStrings(arguments) { argv in
            withCStrings(environment) { envp in
                posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp)
            }
        }
        return status == 0 ? pid : nil
    }

    private static func withCStrings<R>(
        _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
    ) -> R {
        var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return body(&pointers)
    }
}
