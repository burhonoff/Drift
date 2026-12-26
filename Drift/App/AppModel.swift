import DriftCore
import DriftEngine
import DriftMeasurement
import Foundation
import Observation

/// Состояние интерфейса. Обновляется раз в секунду из `TrafficEngine`.
@MainActor
@Observable
final class AppModel {
    /// Окна, которым нужны подробности каждую секунду.
    enum Viewer { case popover, processes }

    enum Ping: Equatable {
        case measuring
        case milliseconds(Double)
        case noAnswer
    }

    struct SpeedPoint: Identifiable, Equatable {
        let id: Int
        let date: Date
        let speed: Speed
    }

    /// Сколько последних секунд показывает мини-график в строке меню.
    static let sparklineLength = 30
    static let chartDuration = 300.0

    let settings: AppSettings
    private(set) var snapshot = TrafficSnapshot.empty
    private(set) var recentSpeeds = [Double](repeating: 0, count: sparklineLength)
    private(set) var speedHistory: [SpeedPoint] = []
    /// Последняя известная раскладка за сегодня: в снимках она бывает не всегда.
    private(set) var todayReport = UsageReport.empty
    /// Когда приложение последний раз передавало данные.
    private(set) var lastActivity: [ProgramID: Date] = [:]
    var connection: ConnectionState?
    private(set) var ping = Ping.measuring
    var isHistoryUnavailable = false

    @ObservationIgnored var engine: TrafficEngine?
    @ObservationIgnored private var viewers: Set<Viewer> = []
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var pointID = 0

    init(settings: AppSettings) { self.settings = settings }

    var formatter: UnitFormatter { settings.formatter }

    func apply(_ snapshot: TrafficSnapshot, at date: Date = Date()) {
        self.snapshot = snapshot
        if let report = snapshot.todayReport { todayReport = report }
        for app in snapshot.active { lastActivity[app.group.id] = date }
        recentSpeeds.removeFirst()
        recentSpeeds.append(snapshot.speed.total)
        pointID += 1
        speedHistory.append(SpeedPoint(id: pointID, date: date, speed: snapshot.speed))
        let start = date.addingTimeInterval(-Self.chartDuration)
        if let first = speedHistory.firstIndex(where: { $0.date >= start }), first > 0 {
            speedHistory.removeFirst(first)
        }
    }

    func setVisible(_ isVisible: Bool, _ viewer: Viewer) {
        if isVisible { viewers.insert(viewer) } else { viewers.remove(viewer) }
        engine?.setDetailed(!viewers.isEmpty)
        if viewer == .popover { isVisible ? startPing() : stopPing() }
    }

    /// Ping отправляет пакеты в интернет, поэтому работает, только пока окно открыто.
    private func startPing() {
        stopPing()
        ping = .measuring
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let host = self?.settings.pingHost.trimmingCharacters(in: .whitespaces) else { return }
                let time = host.isEmpty ? nil : await Pinger.measure(host: host)
                guard !Task.isCancelled else { return }
                self?.ping = time.map { .milliseconds($0) } ?? .noAnswer
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func stopPing() {
        pingTask?.cancel()
        pingTask = nil
    }

    #if DEBUG
    /// Для проверки внешнего вида на готовых данных.
    func setPreview(ping: Ping) { self.ping = ping }
    #endif
}
