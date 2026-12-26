import Foundation

/// Понятные описания частых системных процессов. Тексты в `ProcessGuide.xcstrings`, ключ — имя процесса.
enum ProcessGuide {
    static func description(for name: String) -> String? {
        let missing = "\u{0}"
        let text = Bundle.main.localizedString(forKey: name, value: missing, table: "ProcessGuide")
        return text == missing ? nil : text
    }
}
