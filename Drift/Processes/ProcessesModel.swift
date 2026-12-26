import DriftCore
import DriftEngine
import DriftStorage
import Foundation
import Observation

/// Состояние окна «Все процессы».
@MainActor
@Observable
final class ProcessesModel {
    let app: AppModel
    var period = ProcessPeriod.today
    var filter = ProcessFilter.all
    var search = ""
    var order = [KeyPathComparator(\ProcessRow.total, order: .reverse)]
    var selection: ProcessRow.ID?
    var expanded: Set<ProcessRow.ID> = []
    var showsCard = true
    /// Раскладка за час, неделю или месяц. Для «сейчас» и «сегодня» хватает снимков.
    private(set) var periodReport: UsageReport?
    var error: String?

    init(app: AppModel) { self.app = app }

    var report: UsageReport { period == .now || period == .today ? app.todayReport : periodReport ?? .empty }

    var rows: [ProcessRow] {
        ProcessRowBuilder(report: report, snapshot: app.snapshot)
            .rows(filter: filter, search: search.trimmingCharacters(in: .whitespaces), only: activeApps, order: order)
    }

    /// Для «сейчас»: все, кто передавал данные в последние 10 секунд. Без запаса строки мигали бы.
    private var activeApps: Set<ProgramID>? {
        guard period == .now else { return nil }
        let start = Date().addingTimeInterval(-10)
        return Set(app.lastActivity.filter { $0.value >= start }.keys)
    }

    func selectedRow(in rows: [ProcessRow]) -> ProcessRow? {
        guard let selection else { return nil }
        for row in rows {
            if row.id == selection { return row }
            if let child = row.children.first(where: { $0.id == selection }) { return child }
        }
        return nil
    }

    var days: Range<DayKey> {
        period.days(today: DayKey(date: Date(), timeZone: .autoupdatingCurrent), monthStartDay: app.settings.monthStartDay)
    }

    /// Обновляет раскладку, пока выбран этот период. Отменяется при смене периода и закрытии окна.
    func pollReport() async {
        periodReport = nil
        guard period != .now, period != .today else { return }
        while !Task.isCancelled {
            let query: UsagePeriod = period == .hour ? .since(Int64(Date().timeIntervalSince1970) - 3600) : .days(days)
            do {
                let report = try await app.engine?.report(for: query)
                guard !Task.isCancelled else { return }
                periodReport = report
            } catch {
                self.error = String(describing: error)
                return
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func selectPeriod(_ period: ProcessPeriod) {
        guard period != self.period else { return }
        self.period = period
        // «Сейчас» интереснее по скорости, остальные периоды — по объёму.
        order = [period == .now
            ? KeyPathComparator(\ProcessRow.speedDown, order: .reverse)
            : KeyPathComparator(\ProcessRow.total, order: .reverse)]
    }
}
