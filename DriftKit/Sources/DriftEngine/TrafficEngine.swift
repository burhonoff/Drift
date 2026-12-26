import DriftCore
import DriftMeasurement
import DriftStorage
import Foundation
import os

/// Раз в секунду снимает показания на фоновой очереди и отдаёт результат на главный поток.
///
/// Всё изменяемое состояние живёт в `queue`, поэтому `@unchecked Sendable` безопасен.
public final class TrafficEngine: @unchecked Sendable {
    public typealias Handler = @MainActor @Sendable (TrafficSnapshot) -> Void

    private let queue = DispatchQueue(label: "drift.engine", qos: .utility)
    private let logger = Logger(subsystem: "Drift", category: "engine")
    private let handler: Handler
    private let processes: ProcessTrafficReading?
    private let store: TrafficStoring
    private var recorder: TrafficRecorder
    private var timer: DispatchSourceTimer?

    /// - Parameter processes: `nil` отключает учёт по программам, общий продолжает работать.
    public init(
        reader: sending InterfaceCountersReading,
        processes: sending ProcessTrafficReading?,
        store: sending TrafficStoring,
        handler: @escaping Handler
    ) {
        self.processes = processes
        self.store = store
        recorder = TrafficRecorder(reader: reader, processes: processes, store: store)
        self.handler = handler
        recorder.onFlushFailure = { [logger] in Self.log($0, to: logger) }
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            // Допуск позволяет системе объединять пробуждения и экономить батарею.
            timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let snapshot = sample()
                DispatchQueue.main.async { [handler = self.handler] in handler(snapshot) }
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Подробности каждую секунду. Включаются, пока открыто окно, которое их показывает.
    public func setDetailed(_ value: Bool) {
        queue.async { [self] in if recorder.isDetailed != value { recorder.isDetailed = value } }
    }

    public func apply(_ settings: EngineSettings) {
        queue.async { [self] in recorder.settings = settings }
    }

    /// Раскладка за период.
    public func report(for period: UsagePeriod) async throws -> UsageReport {
        try await perform { try $0.recorder.report(for: period) }
    }

    /// История по дням и по часам (ключ — начало часа, секунды Unix). `nil` — весь трафик.
    public func history(
        of programs: Set<ProgramID>?, days: Range<DayKey>, hoursSince time: Int64
    ) async throws -> (daily: [DayKey: Traffic], hourly: [Int64: Traffic]) {
        try await perform {
            try $0.recorder.flush(uptime: Self.uptime, date: Date())
            return (try $0.store.daily(of: programs, in: days), try $0.store.hourly(of: programs, since: time))
        }
    }

    /// Записи для экспорта.
    public func records(in days: Range<DayKey>) async throws -> [UsageRecord] {
        try await perform {
            try $0.recorder.flush(uptime: Self.uptime, date: Date())
            return try $0.store.records(in: days)
        }
    }

    private func perform<Value: Sendable>(
        _ body: @escaping @Sendable (TrafficEngine) throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in continuation.resume(with: Result { try body(self) }) }
        }
    }

    /// Последнее сохранение перед выходом. Закрывает `nettop`.
    public func shutDown() {
        saveNow()
        queue.sync {
            timer?.cancel()
            timer = nil
            processes?.stop()
        }
    }

    /// Последний замер и запись на диск. Блокирует вызывающий поток, пока данные не сохранены:
    /// вызывается перед сном и при выходе, когда откладывать нельзя.
    public func saveNow() {
        queue.sync {
            // Результат не показываем: с прошлого замера прошли доли секунды, скорость была бы неточной.
            _ = sample()
            do { try recorder.flush(uptime: Self.uptime, date: Date()) } catch { Self.log(error, to: logger) }
        }
    }

    private func sample() -> TrafficSnapshot {
        recorder.sample(uptime: Self.uptime, date: Date(), timeZone: .autoupdatingCurrent)
    }

    private static func log(_ error: Error, to logger: Logger) {
        logger.error("Не удалось сохранить историю: \(String(describing: error), privacy: .public)")
    }

    /// Монотонные секунды, включая время сна.
    private static var uptime: TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}
