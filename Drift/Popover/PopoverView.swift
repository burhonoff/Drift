import DriftCore
import DriftEngine
import DriftMeasurement
import SwiftUI

/// Окно по клику на значок в строке меню.
struct PopoverView: View {
    private static let appLimit = 5
    private static let rowHeight: CGFloat = 22

    let model: AppModel
    var openProcesses: () -> Void = {}
    var openSettings: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            speeds
            SpeedChart(points: model.speedHistory, formatter: model.formatter)
                .frame(height: 72)
            ConnectionLine(model: model)
            Divider()
            now
            Divider()
            today
            Divider()
            MonthSection(model: model)
            if model.isHistoryUnavailable {
                Label(
                    "History can’t be saved. Data will be lost when you quit.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            buttons
        }
        .monospacedDigit()
        .padding(16)
        .frame(width: 370)
    }

    private var speeds: some View {
        HStack(spacing: 16) {
            speed("Download", systemImage: "arrow.down", color: .download, value: model.snapshot.speed.down)
            speed("Upload", systemImage: "arrow.up", color: .upload, value: model.snapshot.speed.up)
        }
    }

    private func speed(
        _ title: LocalizedStringKey, systemImage: String, color: Color, value: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text(title).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(color)
            }
            .font(.caption)
            Text(model.formatter.speed(value)).font(.title2.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Сейчас

    private var now: some View {
        section("Now") {
            let apps = model.snapshot.active.prefix(Self.appLimit)
            ForEach(apps, id: \.group.id) { app in
                HStack(spacing: 8) {
                    AppLabel(group: app.group)
                    Spacer(minLength: 8)
                    Text("↓ \(model.formatter.processSpeed(app.speed.down))")
                        .frame(width: 80, alignment: .trailing)
                    Text("↑ \(model.formatter.processSpeed(app.speed.up))")
                        .foregroundStyle(.secondary)
                        .frame(width: 80, alignment: .trailing)
                }
                .font(.callout)
                .frame(height: Self.rowHeight)
                .accessibilityElement(children: .combine)
            }
        } placeholder: {
            if !model.snapshot.hasProcesses {
                Text("Per-app data is unavailable right now.")
            } else if model.snapshot.active.isEmpty {
                Text("Nothing is using the network.")
            }
        }
    }

    // MARK: - Сегодня

    private var today: some View {
        let report = model.todayReport
        let total = max(model.snapshot.today.total, 1)
        return section("Today", detail: model.formatter.size(model.snapshot.today.total)) {
            ForEach(report.groups.prefix(Self.appLimit), id: \.group.id) { app in
                let share = Double(app.usage.traffic.total) / Double(total)
                HStack(spacing: 8) {
                    AppLabel(group: app.group)
                    Spacer(minLength: 8)
                    ShareBar(share: share).frame(width: 56, height: 5)
                    Text(model.formatter.percent(share))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                    Text(model.formatter.size(app.usage.traffic.total))
                        .frame(width: 62, alignment: .trailing)
                }
                .font(.callout)
                .frame(height: Self.rowHeight)
                .accessibilityElement(children: .combine)
            }
        } placeholder: {
            if report.groups.isEmpty { Text("No data yet.") }
        }
    }

    /// Высота списка постоянная, чтобы окно не прыгало, когда меняется число строк.
    private func section(
        _ title: LocalizedStringKey, detail: String? = nil,
        @ViewBuilder rows: () -> some View, @ViewBuilder placeholder: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let detail { Text(detail).font(.headline) }
            }
            VStack(spacing: 0) { rows() }
                .frame(height: Self.rowHeight * CGFloat(Self.appLimit), alignment: .top)
                .overlay(alignment: .topLeading) {
                    placeholder()
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                }
        }
    }

    private var buttons: some View {
        HStack {
            Button("All Processes", action: openProcesses)
            Spacer()
            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
            }
            .keyboardShortcut(",")
            .help("Settings")
            Button { NSApp.terminate(nil) } label: {
                Label("Quit", systemImage: "power").labelStyle(.iconOnly)
            }
            .keyboardShortcut("q")
            .help("Quit")
        }
    }
}

/// Значок и имя приложения.
struct AppLabel: View {
    let group: ProgramGroup

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: AppIcons.icon(for: group.path))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(verbatim: group.displayName).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct ShareBar: View {
    let share: Double
    var color = Color.accentColor

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color)
                    .frame(width: geometry.size.width * min(max(share, 0), 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Состояние сети, её тип и время ответа.
private struct ConnectionLine: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(isOffline ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(title)
            if model.connection?.usesVPN == true, !isOffline {
                Text(verbatim: "VPN")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }
            Spacer()
            if !isOffline { Text(ping).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private var isOffline: Bool { model.connection?.isOnline == false }

    private var title: LocalizedStringKey {
        guard let connection = model.connection else { return "Checking connection…" }
        guard connection.isOnline else { return "No connection" }
        return connection.network?.title ?? "Connected"
    }

    private var symbol: String {
        isOffline ? "wifi.slash" : model.connection?.network?.symbol ?? "network"
    }

    private var ping: LocalizedStringKey {
        switch model.ping {
        case .measuring: "Ping …"
        case .milliseconds(let value): "Ping \(Int(value.rounded())) ms"
        case .noAnswer: "Ping: no answer"
        }
    }
}

extension NetworkKind {
    var title: LocalizedStringKey {
        switch self {
        case .wifi: "Wi-Fi"
        case .ethernet: "Cable"
        case .hotspot: "Phone hotspot"
        }
    }

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .hotspot: "personalhotspot"
        }
    }
}
