import DriftCore

/// Процесс на конкретном запуске. Одного PID мало: система выдаёт его повторно.
public struct ProcessInstance: Hashable, Sendable {
    public let pid: Int32
    /// Микросекунды Unix. `nil`, если процесс уже завершился.
    public let startTime: Int64?

    public init(pid: Int32, startTime: Int64?) {
        self.pid = pid
        self.startTime = startTime
    }
}

/// Сколько процесс передал между двумя замерами, по путям.
public struct ProcessDelta: Equatable, Sendable {
    public let process: ProcessInstance
    public let name: String
    public let traffic: [FlowPath: Traffic]
}

/// Превращает накопленные значения `nettop` в приращения.
///
/// Объём берётся из строки процесса: она помнит и закрытые соединения. Строки соединений
/// показывают только, каким путём шли данные.
struct ProcessTrafficCalculator {
    private struct State {
        var instance: ProcessInstance
        var bytes: Traffic
        var flows: [Int: NettopFlow]
        var mainPath: FlowPath?
        var lastSeen: Int
    }

    private struct Key: Hashable {
        let pid: Int32
        let name: String
    }

    private let startTime: (Int32) -> Int64?
    private var states: [Key: State] = [:]
    private var sampleNumber = 0
    /// Новый `nettop` не знает о соединениях, закрытых при прежнем.
    private var isFirstSampleOfRun = true
    private var hasBaseline = false
    private var usualPath = FlowPath.unknown

    init(startTime: @escaping (Int32) -> Int64?) {
        self.startTime = startTime
    }

    /// Процессы из последних замеров, которые ещё работали, когда мы их видели.
    var liveProcesses: [(instance: ProcessInstance, name: String)] {
        states.compactMap { key, state in
            state.lastSeen >= sampleNumber - 1 && state.instance.startTime != nil ? (state.instance, key.name) : nil
        }
    }

    /// `nettop` запущен заново.
    mutating func sourceRestarted() { isFirstSampleOfRun = true }

    mutating func update(with sample: NettopSample) -> [ProcessDelta] {
        sampleNumber += 1
        defer {
            isFirstSampleOfRun = false
            hasBaseline = true
            if sampleNumber % 60 == 0 { forgetFinished() }
        }
        updateUsualPath(sample)
        let keys = Set(sample.map { Key(pid: $0.pid, name: $0.name) })
        return sample.compactMap { process in
            let key = Key(pid: process.pid, name: process.name)
            // Процесс сменил имя (exec): это всё тот же счётчик.
            if states[key] == nil,
               let old = states.first(where: { $0.key.pid == key.pid && !keys.contains($0.key) }),
               old.value.lastSeen == sampleNumber - 1 {
                states[key] = states.removeValue(forKey: old.key)
            }
            return update(process, key: key)
        }
    }

    private mutating func update(_ process: NettopProcess, key: Key) -> ProcessDelta? {
        let known = states[key]
        if let known, known.bytes == process.bytes, !isFirstSampleOfRun {
            states[key]?.lastSeen = sampleNumber
            return nil
        }
        // Завершившийся процесс ещё несколько секунд виден в nettop, поэтому `nil` — это прежний запуск.
        let start = startTime(process.pid) ?? known?.instance.startTime
        let instance = ProcessInstance(pid: process.pid, startTime: start)
        let previous = known.flatMap { $0.instance == instance || $0.instance.startTime == nil ? $0 : nil }

        var flows: [Int: NettopFlow] = [:]
        for flow in process.flows {
            // Одинаковые строки (несколько сокетов на одном порту) складываем.
            let sum = flow.bytes + (flows[flow.id]?.bytes ?? .zero)
            flows[flow.id] = NettopFlow(id: flow.id, path: flow.path, bytes: sum)
        }
        var byPath: [FlowPath: Traffic] = [:]
        for flow in flows.values {
            let delta = flow.bytes.subtractingClamped(previous?.flows[flow.id]?.bytes ?? .zero)
            if !delta.isZero { byPath[flow.path, default: .zero] += delta }
        }
        let vanished = previous?.flows.values.first { flows[$0.id] == nil }?.path
        let mainPath = byPath.max { $0.value.total < $1.value.total }?.key ?? previous?.mainPath

        states[key] = State(
            instance: instance, bytes: process.bytes, flows: flows, mainPath: mainPath, lastSeen: sampleNumber
        )
        // Самый первый замер: в нём накопленное до запуска Drift.
        guard hasBaseline else { return nil }

        let isContinuous = !isFirstSampleOfRun
            && process.bytes.down >= (previous?.bytes.down ?? 0)
            && process.bytes.up >= (previous?.bytes.up ?? 0)
        if isContinuous {
            let total = process.bytes.subtractingClamped(previous?.bytes ?? .zero)
            byPath = fit(byPath, to: total, remainder: vanished ?? mainPath ?? usualPath)
        }
        // Иначе счётчик процесса начат заново. Сравнивать его с прежним нельзя, а счётчики самих
        // соединений ядро не сбрасывает: их прирост и есть расход, без повторов.
        byPath[.ignored] = nil
        if let unknown = byPath.removeValue(forKey: .unknown) { byPath[usualPath, default: .zero] += unknown }
        guard !byPath.isEmpty else { return nil }
        return ProcessDelta(process: instance, name: process.name, traffic: byPath)
    }

    /// Приводит разбивку по путям к точному объёму. Байты соединений, закрытых между замерами,
    /// в строках соединений уже не видны и достаются пути `remainder`.
    private func fit(_ parts: [FlowPath: Traffic], to total: Traffic, remainder: FlowPath) -> [FlowPath: Traffic] {
        var left = total
        var result: [FlowPath: Traffic] = [:]
        for (path, bytes) in parts.sorted(by: { $0.value.total > $1.value.total }) {
            let part = Traffic(down: min(bytes.down, left.down), up: min(bytes.up, left.up))
            left = left.subtractingClamped(part)
            if !part.isZero { result[path] = part }
        }
        if !left.isZero { result[remainder, default: .zero] += left }
        return result
    }

    /// Каким путём сейчас идёт большинство соединений: через VPN или напрямую.
    private mutating func updateUsualPath(_ sample: NettopSample) {
        var counts: [FlowPath: Int] = [:]
        for process in sample {
            for flow in process.flows {
                switch flow.path {
                case .tunnel: counts[.tunnel, default: 0] += 1
                case .physical(let interface, false):
                    counts[.physical(interface: interface, isLocal: false), default: 0] += 1
                default: break
                }
            }
        }
        if let path = counts.max(by: { $0.value < $1.value })?.key { usualPath = path }
    }

    /// Живой процесс может исчезнуть из вывода и вернуться, поэтому забываем только завершённые.
    private mutating func forgetFinished() {
        states = states.filter { key, state in
            state.lastSeen > sampleNumber - 60
                || (state.instance.startTime != nil && startTime(key.pid) == state.instance.startTime)
        }
    }
}
