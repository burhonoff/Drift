import DriftCore
import Foundation
import os

/// Расход одной программы за прошедший промежуток, по путям.
public struct ProgramDelta: Sendable {
    public let program: Program
    public let traffic: [FlowPath: Traffic]

    public init(program: Program, traffic: [FlowPath: Traffic]) {
        self.program = program
        self.traffic = traffic
    }
}

public enum ProcessReading: Sendable {
    /// `nettop` не работает. Общий счётчик от этого не зависит.
    case unavailable
    /// Работает, но нового замера ещё нет.
    case noNewData
    case deltas([ProgramDelta])
}

public protocol ProcessTrafficReading {
    /// Вызывается раз в секунду. Не блокирует.
    func read(uptime: TimeInterval) -> ProcessReading
    /// Процессы с соединениями, которые сейчас работают.
    func runningProcesses() -> [RunningProcess]
    /// Замеры раз в секунду, пока их кто-то видит. Иначе раз в две: так `nettop` нагружает процессор меньше.
    func setDetailed(_ isDetailed: Bool)
    func stop()
}

/// Держит один `nettop` и перезапускает его при сбое.
public final class ProcessTrafficMonitor: ProcessTrafficReading {
    private struct Session {
        let runner: NettopProcessRunner
        let interval: Int
        var parser = NettopParser()
        /// Опросы подряд без данных. Считаем опросы, а не секунды: во время сна их нет,
        /// и пробуждение не выглядит зависанием.
        var silentReads = 0

        init?(interval: Int) {
            guard let runner = NettopProcessRunner(interval: interval) else { return nil }
            self.runner = runner
            self.interval = interval
        }

        mutating func read() -> (samples: [NettopSample], isClosed: Bool) {
            let output = runner.read()
            parser.feed(output.bytes)
            // Замер приходит одной пачкой за несколько миллисекунд, а опрос с ним не связан. Если пачка
            // застигнута на середине, остаток придёт к следующему опросу и просто продолжит счёт.
            let samples = parser.takeSamples(isIdle: true)
            silentReads = samples.isEmpty ? silentReads + 1 : 0
            return (samples, output.isClosed)
        }

        var isStuck: Bool { silentReads >= 10 * interval }
    }

    private static let maximumRestartDelay = 60.0

    private let logger = Logger(subsystem: "Drift", category: "nettop")
    private let resolver = ProgramResolver()
    private var calculator = ProcessTrafficCalculator(startTime: ProcessInfoReader.startTime)
    private var session: Session?
    /// Сменщик с другим интервалом. Прежний `nettop` работает, пока новый не даст первые данные,
    /// иначе расход за время запуска потерялся бы.
    private var successor: Session?
    private var interval = 2
    private var restartDelay = 1.0
    private var nextStart: TimeInterval = 0

    public init() {}

    public func setDetailed(_ isDetailed: Bool) { interval = isDetailed ? 1 : 2 }

    public func read(uptime: TimeInterval) -> ProcessReading {
        guard session != nil else {
            guard uptime >= nextStart else { return .unavailable }
            return start(uptime: uptime)
        }
        let (samples, isClosed) = session!.read()
        var deltas = samples.flatMap { calculator.update(with: $0) }
        var hasData = !samples.isEmpty

        if isClosed || session!.isStuck {
            successor = nil
            fail(isClosed ? "завершился" : "молчит", uptime: uptime)
        } else {
            if hasData { restartDelay = 1 }
            if let first = takeOver() {
                deltas += calculator.update(with: first)
                hasData = true
            }
        }
        guard hasData else { return session == nil ? .unavailable : .noNewData }
        return .deltas(deltas.map { delta in
            ProgramDelta(
                program: resolver.program(for: delta.process, shortName: delta.name),
                traffic: delta.traffic
            )
        })
    }

    public func runningProcesses() -> [RunningProcess] {
        calculator.liveProcesses.compactMap { instance, name in
            guard let start = instance.startTime else { return nil }
            let program = resolver.program(for: instance, shortName: name)
            return RunningProcess(pid: instance.pid, startTime: start, program: program.id)
        }
    }

    public func stop() {
        session = nil
        successor = nil
        nextStart = .infinity
    }

    private func start(uptime: TimeInterval) -> ProcessReading {
        calculator.sourceRestarted()
        session = Session(interval: interval)
        guard session != nil else {
            fail("не запустился", uptime: uptime)
            return .unavailable
        }
        return .noNewData
    }

    /// Готовит смену интервала. Возвращает замер, с которого продолжает новый `nettop`.
    private func takeOver() -> NettopSample? {
        guard session?.interval != interval else {
            successor = nil
            return nil
        }
        if successor?.interval != interval { successor = Session(interval: interval) }
        guard successor != nil else { return nil }
        let (samples, isClosed) = successor!.read()
        if isClosed || successor!.isStuck {
            successor = nil
            return nil
        }
        // Более ранние замеры сменщика прежний nettop уже посчитал.
        guard let latest = samples.last else { return nil }
        session = successor
        successor = nil
        calculator.sourceRestarted()
        return latest
    }

    private func fail(_ reason: String, uptime: TimeInterval) {
        logger.error("nettop \(reason, privacy: .public), повтор через \(self.restartDelay) с")
        session = nil
        nextStart = uptime + restartDelay
        restartDelay = min(restartDelay * 2, Self.maximumRestartDelay)
    }
}
