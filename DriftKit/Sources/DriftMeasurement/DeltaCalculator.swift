import DriftCore

/// Превращает показания счётчиков в приращения между замерами.
///
/// Своя база у каждого интерфейса, поэтому переход с Wi-Fi на кабель не даёт скачков.
/// Новый интерфейс и сброшенный счётчик только задают новую базу и трафика не добавляют.
public struct DeltaCalculator: Sendable {
    private struct Baseline {
        let index: UInt32
        let bytes: Traffic
    }

    private var baselines: [String: Baseline] = [:]

    public init() {}

    public mutating func update(with counters: [InterfaceCounters]) -> [NetworkKind: Traffic] {
        var result: [NetworkKind: Traffic] = [:]
        var next: [String: Baseline] = [:]
        for current in counters {
            next[current.name] = Baseline(index: current.index, bytes: current.bytes)
            guard let previous = baselines[current.name],
                  previous.index == current.index,
                  current.bytes.down >= previous.bytes.down,
                  current.bytes.up >= previous.bytes.up
            else { continue }
            let delta = Traffic(
                down: current.bytes.down - previous.bytes.down,
                up: current.bytes.up - previous.bytes.up
            )
            if !delta.isZero { result[current.kind, default: .zero] += delta }
        }
        // Пропавшие интерфейсы забываем: вернувшийся начнёт с новой базы.
        baselines = next
        return result
    }
}
