import DriftCore
import Foundation

/// Разбирает вывод `nettop -x -n -L 0 -J interface,state,bytes_in,bytes_out`.
///
/// Каждый замер начинается с заголовка. Дальше строка процесса и под ней его соединения:
///
///     ,interface,state,bytes_in,bytes_out,
///     Google Chrome H.5151,,,2762714,206482,
///     tcp4 10.0.0.2:59182<->93.184.216.34:443,en0,Established,3929,3710,
///
/// Вывод приходит кусками, которые могут рваться посреди строки.
public struct NettopParser: Sendable {
    /// Без ограничения сломанный вывод без переводов строк занял бы всю память.
    private static let maximumLineLength = 4096

    private var line: [UInt8] = []
    private var skipsLine = false
    private var current: NettopSample?
    private var completed: [NettopSample] = []
    private var hasFinishedFirstSample = false

    public init() {}

    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            if byte == UInt8(ascii: "\n") {
                if !skipsLine { parseLine() }
                line.removeAll(keepingCapacity: true)
                skipsLine = false
            } else if line.count < Self.maximumLineLength {
                line.append(byte)
            } else {
                skipsLine = true
            }
        }
    }

    /// Готовые замеры.
    /// - Parameter isIdle: вывод затих, значит и последний замер уже пришёл целиком. Без этого
    ///   он считался бы законченным только через секунду, с приходом следующего заголовка.
    ///   К первому замеру это не относится: он задаёт базу, и если принять его неполным,
    ///   остальные процессы выглядели бы новыми вместе со всем накопленным трафиком.
    public mutating func takeSamples(isIdle: Bool) -> [NettopSample] {
        if isIdle, hasFinishedFirstSample, line.isEmpty, let sample = current, !sample.isEmpty {
            completed.append(sample)
            current = []
        }
        defer { completed.removeAll(keepingCapacity: true) }
        return completed
    }

    private mutating func parseLine() {
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        guard let fields = Self.fields(line) else { return }
        if fields.isHeader {
            if let current, !current.isEmpty {
                completed.append(current)
                hasFinishedFirstSample = true
            }
            current = []
            return
        }
        // До первого заголовка строки могли прийти с середины замера.
        guard current != nil else { return }
        if let flow = Self.flow(fields) {
            guard let last = current?.indices.last, !flow.bytes.isZero else { return }
            current?[last].flows.append(flow)
        } else if let process = Self.process(fields) {
            current?.append(process)
        }
    }

    private struct Fields {
        let name: ArraySlice<UInt8>
        let interface: ArraySlice<UInt8>
        let down: ArraySlice<UInt8>
        let up: ArraySlice<UInt8>

        var isHeader: Bool { name.isEmpty && down.elementsEqual("bytes_in".utf8) && up.elementsEqual("bytes_out".utf8) }
    }

    /// Режем с конца: в имени процесса тоже может быть запятая.
    private static func fields(_ line: [UInt8]) -> Fields? {
        guard line.last == UInt8(ascii: ",") else { return nil }
        var rest = line.dropLast()
        func pop() -> ArraySlice<UInt8>? {
            guard let comma = rest.lastIndex(of: UInt8(ascii: ",")) else { return nil }
            defer { rest = rest[..<comma] }
            return rest[(comma + 1)...]
        }
        guard let up = pop(), let down = pop(), pop() != nil, let interface = pop() else { return nil }
        return Fields(name: rest, interface: interface, down: down, up: up)
    }

    private static func process(_ fields: Fields) -> NettopProcess? {
        // PID после последней точки: в имени точки встречаются часто.
        guard let dot = fields.name.lastIndex(of: UInt8(ascii: ".")),
              let pid = number(fields.name[(dot + 1)...]).flatMap(Int32.init(exactly:)),
              let bytes = traffic(fields) else { return nil }
        return NettopProcess(pid: pid, name: String(decoding: fields.name[..<dot], as: UTF8.self), bytes: bytes)
    }

    private static func flow(_ fields: Fields) -> NettopFlow? {
        // Дешёвая проверка: у соединения имя начинается с протокола и содержит «<->».
        guard let arrow = arrowIndex(fields.name),
              let space = fields.name.firstIndex(of: UInt8(ascii: " ")), space < arrow else { return nil }
        let interface = String(decoding: fields.interface, as: UTF8.self)
        let bytes = traffic(fields) ?? .zero
        guard !bytes.isZero else { return NettopFlow(id: 0, path: .unknown, bytes: .zero) }
        var hasher = Hasher()
        for byte in fields.name { hasher.combine(byte) }
        hasher.combine(interface)
        let scope = FlowScope(
            local: fields.name[(space + 1)..<arrow],
            remote: fields.name[(arrow + 3)...]
        )
        return NettopFlow(id: hasher.finalize(), path: scope.path(interface: interface), bytes: bytes)
    }

    private static func arrowIndex(_ name: ArraySlice<UInt8>) -> Int? {
        var index = name.startIndex
        while index + 2 < name.endIndex {
            if name[index] == UInt8(ascii: "<"), name[index + 1] == UInt8(ascii: "-"),
               name[index + 2] == UInt8(ascii: ">") { return index }
            index += 1
        }
        return nil
    }

    private static func traffic(_ fields: Fields) -> Traffic? {
        guard let down = number(fields.down), let up = number(fields.up) else { return nil }
        return Traffic(down: down, up: up)
    }

    private static func number(_ digits: ArraySlice<UInt8>) -> UInt64? {
        guard !digits.isEmpty else { return nil }
        var value: UInt64 = 0
        for byte in digits {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
            let (scaled, overflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, carry) = scaled.addingReportingOverflow(UInt64(byte - UInt8(ascii: "0")))
            guard !overflow, !carry else { return nil }
            value = sum
        }
        return value
    }
}
