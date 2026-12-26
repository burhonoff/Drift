import AppKit
import DriftCore
import DriftEngine
import Observation
import UserNotifications

/// Показывает уведомления системы.
@MainActor
@Observable
final class NotificationService: NSObject {
    /// `nil`, пока система не ответила.
    private(set) var isAllowed: Bool?
    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var evaluator: AlertEvaluator

    init(settings: AppSettings) {
        self.settings = settings
        evaluator = AlertEvaluator(shown: settings.shownAlerts)
        super.init()
    }

    func start() {
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshStatus() }
    }

    func requestPermission() async {
        let wasAllowed = isAllowed == true
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refreshStatus()
        // До разрешения система ничего не показывала: уже пройденный лимит надо сообщить сейчас.
        if isAllowed == true, !wasAllowed { evaluator = AlertEvaluator() }
    }

    func refreshStatus() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        isAllowed = status == .notDetermined ? nil : status != .denied
    }

    func process(_ snapshot: TrafficSnapshot, isOnline: Bool?, network: NetworkKind?) {
        let input = AlertEvaluator.Input(
            day: DayKey(date: Date(), timeZone: .autoupdatingCurrent),
            monthStartDay: settings.monthStartDay,
            snapshot: snapshot,
            foreground: NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map { ProgramID($0) },
            isOnline: isOnline,
            network: network
        )
        let alerts = evaluator.evaluate(input, settings: settings.alerts)
        guard !alerts.isEmpty else { return }
        settings.shownAlerts = evaluator.shown
        alerts.forEach(show)
    }

    private func show(_ alert: Alert) {
        let content = UNMutableNotificationContent()
        let formatter = settings.formatter
        switch alert {
        case .appDailyLimit(let app, let used):
            content.title = String(localized: "\(app.displayName) used a lot of data")
            content.body = String(localized: "\(formatter.size(used)) today.")
        case .backgroundDownload(let app, let speed, let duration):
            content.title = String(localized: "\(app.displayName) is downloading in the background")
            content.body = String(localized: "\(formatter.speed(speed)), minutes: \(Int(duration / 60)).")
        case .hotspotBackground(let app, let used):
            content.title = String(localized: "\(app.displayName) is using your phone hotspot")
            content.body = String(localized: "\(formatter.size(used)) in the background today.")
        case .newApp(let app):
            content.title = String(localized: "New app online: \(app.displayName)")
            content.body = app.path ?? ""
        case .totalLimit(let period, let percent, let used, let limit):
            content.title = switch (period, percent) {
            case (.day, 100): String(localized: "Daily limit reached")
            case (.day, _): String(localized: "80% of the daily limit used")
            case (.month, 100): String(localized: "Monthly limit reached")
            case (.month, _): String(localized: "80% of the monthly limit used")
            case (.hotspot, 100): String(localized: "Hotspot limit reached")
            case (.hotspot, _): String(localized: "80% of the hotspot limit used")
            }
            content.body = String(localized: "\(formatter.size(used)) of \(formatter.size(limit)).")
        case .connectionLost:
            content.title = String(localized: "Connection lost")
        case .connectionRestored:
            content.title = String(localized: "Connection restored")
        }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }
}

extension NotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async { await MainActor.run { onOpen() } }
}
