import DriftCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let notifications: NotificationService
    let launchAtLogin: LaunchAtLogin

    var body: some View {
        TabView {
            GeneralSettings(settings: model.settings, launchAtLogin: launchAtLogin)
                .tabItem { Label("General", systemImage: "gearshape") }
            NotificationSettings(settings: model.settings, notifications: notifications)
                .tabItem { Label("Notifications", systemImage: "bell") }
            DataSettings(model: model)
                .tabItem { Label("Data", systemImage: "externaldrive") }
        }
        .frame(width: 520, height: 560)
    }
}

private struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    let launchAtLogin: LaunchAtLogin

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled }, set: { launchAtLogin.set($0) }
                ))
                if launchAtLogin.status == .requiresApproval {
                    LabeledContent("Allow Drift in System Settings.") {
                        Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let error = launchAtLogin.error {
                    Text(verbatim: error).foregroundStyle(.red)
                }
            }
            Section("Menu Bar") {
                Toggle("Speed", isOn: $settings.showsSpeed)
                Toggle("Traffic today", isOn: $settings.showsToday)
                Toggle("Graph", isOn: $settings.showsSparkline)
                Toggle("Most active app", isOn: $settings.showsActiveApp)
            }
            Section("Measurement") {
                Picker("Speed units", selection: $settings.speedUnit) {
                    Text("MB/s").tag(SpeedUnit.bytes)
                    Text("Mbit/s").tag(SpeedUnit.bits)
                }
                Picker("Month starts on day", selection: $settings.monthStartDay) {
                    ForEach(1...31, id: \.self) { Text(verbatim: "\($0)").tag($0) }
                }
                TextField("Ping server", text: $settings.pingHost)
                Text("Drift contacts this server only while the menu bar window is open.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin.refresh() }
    }
}

private struct NotificationSettings: View {
    @Bindable var settings: AppSettings
    let notifications: NotificationService

    var body: some View {
        Form {
            if notifications.isAllowed != true {
                Section {
                    LabeledContent("Notifications are not allowed yet.") {
                        if notifications.isAllowed == nil {
                            Button("Allow…") { Task { await notifications.requestPermission() } }
                        } else {
                            Button("Open System Settings", action: openSystemSettings)
                        }
                    }
                }
            }
            Section("Apps") {
                Toggle("App exceeds a daily volume", isOn: $settings.alertsOnAppLimit)
                if settings.alertsOnAppLimit { gigabytes("Volume", $settings.appLimitGB) }
                Toggle("Long, fast download in the background", isOn: $settings.alertsOnBackground)
                if settings.alertsOnBackground {
                    number("Faster than, MB/s", $settings.backgroundSpeedMB)
                    LabeledContent("Longer than, minutes") {
                        HStack(spacing: 6) {
                            Text(verbatim: "\(settings.backgroundMinutes)").monospacedDigit()
                            Stepper("Longer than, minutes", value: $settings.backgroundMinutes, in: 1...240)
                                .labelsHidden()
                        }
                    }
                }
                Toggle("App goes online for the first time", isOn: $settings.alertsOnNewApps)
            }
            Section("Limits, at 80% and 100%") {
                Toggle("Daily limit", isOn: $settings.alertsOnDayLimit)
                if settings.alertsOnDayLimit { gigabytes("Volume", $settings.dayLimitGB) }
                Toggle("Monthly limit", isOn: $settings.alertsOnMonthLimit)
                if settings.alertsOnMonthLimit { gigabytes("Volume", $settings.monthLimitGB) }
            }
            Section("Phone Hotspot") {
                Toggle("Monthly hotspot limit", isOn: $settings.alertsOnHotspotLimit)
                if settings.alertsOnHotspotLimit { gigabytes("Volume", $settings.hotspotLimitGB) }
                Toggle("App uses the hotspot in the background", isOn: $settings.alertsOnHotspotBackground)
                if settings.alertsOnHotspotBackground { number("More than, MB a day", $settings.hotspotBackgroundMB) }
                Text("Detects iPhone and Bluetooth hotspots. An Android hotspot over Wi-Fi usually looks like regular Wi-Fi.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Network") {
                Toggle("Connection lost and restored", isOn: $settings.alertsOnConnection)
            }
            if !settings.excludedApps.isEmpty {
                Section("No Notifications For") {
                    ForEach(settings.excludedApps.sorted { $0.value < $1.value }, id: \.key) { id, name in
                        LabeledContent {
                            Button("Remove") { settings.excludedApps[id] = nil }
                        } label: {
                            Text(verbatim: name)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await notifications.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await notifications.refreshStatus() }
        }
    }

    private func gigabytes(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                field(value)
                Text("GB")
            }
        }
    }

    private func number(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        LabeledContent(title) { field(value) }
    }

    private func field(_ value: Binding<Double>) -> some View {
        TextField("", value: Binding(
            get: { value.wrappedValue }, set: { value.wrappedValue = min(max($0, 0.1), 1_000_000) }
        ), format: .number.precision(.fractionLength(0...2)))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .frame(width: 80)
    }

    private func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct DataSettings: View {
    let model: AppModel
    @State private var error: String?
    /// Более короткий срок сразу удаляет часть истории, поэтому сначала спрашиваем.
    @State private var pendingKeepDays: Int?

    var body: some View {
        Form {
            Section("History") {
                Picker("Keep history", selection: Binding(get: { model.settings.keepDays }, set: select)) {
                    Text("1 month").tag(31)
                    Text("3 months").tag(92)
                    Text("6 months").tag(183)
                    Text("1 year").tag(365)
                    Text("2 years").tag(730)
                    Text("Forever").tag(0)
                }
                Text("Everything stays on this Mac. Drift doesn’t read the contents of your traffic or send any statistics.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Export to CSV") {
                LabeledContent("Totals by day and network") { Button("Export…") { export(.totals) } }
                LabeledContent("By process") { Button("Export…") { export(.processes) } }
                if let error { Text(verbatim: error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Delete older history?",
            isPresented: Binding(get: { pendingKeepDays != nil }, set: { if !$0 { pendingKeepDays = nil } }),
            presenting: pendingKeepDays
        ) { days in
            Button("Delete", role: .destructive) { model.settings.keepDays = days }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Records older than the selected period will be deleted. This can’t be undone.")
        }
    }

    private func select(_ days: Int) {
        let current = model.settings.keepDays
        if days != 0, current == 0 || days < current { pendingKeepDays = days } else { model.settings.keepDays = days }
    }

    private func export(_ kind: CSVExporter.Kind) {
        error = nil
        let end = DayKey(date: Date(), timeZone: .autoupdatingCurrent).adding(days: 1)
        CSVExporter.export(kind, days: DayKey(year: 2000, month: 1, day: 1)..<end, engine: model.engine) { error = $0 }
    }
}
