import Darwin
import DriftCore

/// Читает 64-битные счётчики физических интерфейсов из ядра.
///
/// Список интерфейсов берётся из `NET_RT_IFLIST2`, а сами значения из `IFMIB_IFDATA`.
/// Причина: процессам без закрытого права `com.apple.private.network.statistics` новые версии
/// macOS отдают в `NET_RT_IFLIST2` поле `if_data64`, обрезанное до 32 бит и округлённое до 1 КБ
/// (проверено на macOS 27.3). `IFMIB_IFDATA` возвращает ту же структуру полностью.
public final class SystemCountersReader: InterfaceCountersReading {
    private struct Interface: Hashable {
        let name: String
        let index: UInt32
    }

    private enum Source {
        case full
        case truncated
    }

    private let classifier: InterfaceClassifier
    private var buffer = [UInt8](repeating: 0, count: 32 * 1024)
    /// Выбирается один раз. Смешивать источники нельзя: переход от обрезанного значения
    /// к полному выглядел бы как скачок на десятки гигабайт.
    private var source: Source?

    public init(classifier: InterfaceClassifier = InterfaceClassifier()) {
        self.classifier = classifier
    }

    public func read() -> [InterfaceCounters]? {
        guard let listed = listInterfaces() else { return nil }
        let kinds = classifier.kinds(for: listed.map(\.0.name))
        return listed.compactMap { interface, truncated in
            guard let kind = kinds[interface.name],
                  let bytes = bytes(of: interface, truncated: truncated) else { return nil }
            return InterfaceCounters(name: interface.name, index: interface.index, kind: kind, bytes: bytes)
        }
    }

    private func bytes(of interface: Interface, truncated: Traffic) -> Traffic? {
        if source == .truncated { return truncated }
        if let full = Self.fullCounters(index: interface.index) {
            source = .full
            return full
        }
        // Источник уже работал: значит, сбой разовый (адаптер только что отключили), замер пропускаем.
        if source == .full { return nil }
        source = .truncated
        return truncated
    }

    /// Все `en*` интерфейсы со значениями из `NET_RT_IFLIST2` (они запасные).
    private func listInterfaces() -> [(Interface, Traffic)]? {
        guard let length = loadInterfaceList() else { return nil }
        var result: [(Interface, Traffic)] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            // Общее начало всех сообщений: длина (2 байта), версия, тип.
            while offset + 4 <= length {
                let size = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size > 0, offset + size <= length else { break }
                defer { offset += size }
                guard Int32(raw[offset + 3]) == RTM_IFINFO2,
                      size >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let index = UInt32(message.ifm_index)
                let body = UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + size)])
                guard Int32(message.ifm_data.ifi_type) == IFT_ETHER,
                      let name = Self.name(in: body), name.hasPrefix("en") else { continue }
                let bytes = Traffic(down: message.ifm_data.ifi_ibytes, up: message.ifm_data.ifi_obytes)
                result.append((Interface(name: name, index: index), bytes))
            }
        }
        return result
    }

    private func loadInterfaceList() -> Int? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        // Список может вырасти между запросами, поэтому увеличиваем буфер и повторяем.
        for _ in 0..<4 {
            var length = buffer.count
            if sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 { return length }
            guard errno == ENOMEM, buffer.count < 4 * 1024 * 1024 else { return nil }
            buffer = [UInt8](repeating: 0, count: buffer.count * 2)
        }
        return nil
    }

    /// Имя лежит в `sockaddr_dl` сразу после заголовка сообщения.
    private static func name(in message: UnsafeRawBufferPointer) -> String? {
        let start = MemoryLayout<if_msghdr2>.size
        let nameOffset = start + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        guard message.count >= nameOffset,
              Int32(message[start + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_family)!]) == AF_LINK
        else { return nil }
        let length = Int(message[start + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen)!])
        guard length > 0, message.count >= nameOffset + length else { return nil }
        return String(decoding: message[nameOffset..<(nameOffset + length)], as: UTF8.self)
    }

    private static func fullCounters(index: UInt32) -> Traffic? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &length, nil, 0) == 0,
              length == MemoryLayout<ifmibdata>.size else { return nil }
        return Traffic(down: data.ifmd_data.ifi_ibytes, up: data.ifmd_data.ifi_obytes)
    }
}
