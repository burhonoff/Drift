import AppKit
import DriftCore
import DriftMeasurement
import SwiftUI

@MainActor
enum ProcessActions {
    static func canReveal(_ row: ProcessRow) -> Bool {
        row.path.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    static func reveal(_ row: ProcessRow) {
        guard let path = row.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// Приложению предлагаем закрыться обычным способом: оно спросит о несохранённых документах.
    static func terminate(_ row: ProcessRow) {
        let allowed = row.processes.filter(ProcessControl.canTerminate)
        if case .group(let id) = row.id {
            let main = allowed.filter { $0.program == id }
                .compactMap { NSRunningApplication(processIdentifier: $0.pid) }
            if !main.isEmpty {
                main.forEach { $0.terminate() }
                return
            }
        }
        allowed.forEach { ProcessControl.terminate($0) }
    }
}

/// Действия с процессом: в карточке и в контекстном меню.
struct ProcessActionButtons: View {
    let row: ProcessRow
    let settings: AppSettings
    let terminate: () -> Void

    var body: some View {
        Button { ProcessActions.reveal(row) } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        .disabled(!ProcessActions.canReveal(row))
        if let group = row.group {
            let isExcluded = settings.isExcluded(group)
            Button { settings.setExcluded(!isExcluded, group) } label: {
                Label(
                    isExcluded ? "Allow Notifications" : "Don’t Notify",
                    systemImage: isExcluded ? "bell" : "bell.slash"
                )
            }
        }
        Button(role: .destructive, action: terminate) {
            Label("Quit Process…", systemImage: "xmark.octagon")
        }
        .disabled(!row.canTerminate)
    }
}

struct TerminateConfirmation: ViewModifier {
    @Binding var row: ProcessRow?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text("Quit “\(row?.name ?? "")”?"),
            isPresented: Binding(get: { row != nil }, set: { if !$0 { row = nil } }),
            presenting: row
        ) { row in
            Button("Quit Process", role: .destructive) { ProcessActions.terminate(row) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Unsaved data in this process may be lost.")
        }
    }
}
