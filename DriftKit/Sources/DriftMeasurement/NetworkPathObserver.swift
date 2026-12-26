import DriftCore
import Foundation
import Network
import os

/// Состояние подключения к сети.
public struct ConnectionState: Equatable, Sendable {
    public var isOnline: Bool
    /// `nil`, если тип сети определить не удалось.
    public var network: NetworkKind?
    public var usesVPN: Bool

    public init(isOnline: Bool, network: NetworkKind?, usesVPN: Bool) {
        self.isOnline = isOnline
        self.network = network
        self.usesVPN = usesVPN
    }
}

/// Следит за подключением и узнаёт раздачу с телефона.
///
/// Раздачу система помечает как дорогое подключение (`isExpensive`). Общий путь при включённом VPN
/// показывает туннель, поэтому за Wi-Fi и кабелем следят отдельные мониторы.
public final class NetworkPathObserver: Sendable {
    private struct Paths {
        var main: NWPath?
        var wifi: NWPath?
        var wired: NWPath?
    }

    private let monitors: [NWPathMonitor]
    private let paths = OSAllocatedUnfairLock(initialState: Paths())

    public init(onChange: @escaping @MainActor @Sendable (ConnectionState) -> Void) {
        let main = NWPathMonitor()
        let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
        let wired = NWPathMonitor(requiredInterfaceType: .wiredEthernet)
        monitors = [main, wifi, wired]
        let queue = DispatchQueue(label: "drift.network-path", qos: .utility)
        let keyPaths: [WritableKeyPath<Paths, NWPath?> & Sendable] = [\.main, \.wifi, \.wired]
        for (monitor, keyPath) in zip(monitors, keyPaths) {
            monitor.pathUpdateHandler = { [paths] path in
                let state = paths.withLock { paths in
                    paths[keyPath: keyPath] = path
                    return paths.main == nil ? nil : Self.state(paths)
                }
                guard let state else { return }
                DispatchQueue.main.async { onChange(state) }
            }
            monitor.start(queue: queue)
        }
    }

    deinit { monitors.forEach { $0.cancel() } }

    /// Интерфейсы, через которые сейчас идёт раздача с телефона.
    public var hotspotInterfaces: Set<String> {
        paths.withLock { paths in
            Set([paths.wifi, paths.wired].compactMap { $0 }
                .filter { $0.status == .satisfied && $0.isExpensive }
                .flatMap { $0.availableInterfaces.map(\.name) })
        }
    }

    private static func state(_ paths: Paths) -> ConnectionState {
        let wired = paths.wired.flatMap { $0.status == .satisfied ? $0 : nil }
        let wifi = paths.wifi.flatMap { $0.status == .satisfied ? $0 : nil }
        let first = paths.main?.availableInterfaces.first
        // Тип берём у интерфейса, через который система реально выходит в сеть. За туннелем
        // его не видно, тогда действует обычный порядок macOS: кабель важнее Wi-Fi.
        let physical: (path: NWPath, kind: NetworkKind)? = switch first?.type {
        case .wifi: wifi.map { ($0, .wifi) }
        case .wiredEthernet: wired.map { ($0, .ethernet) }
        default: wired.map { ($0, .ethernet) } ?? wifi.map { ($0, .wifi) }
        }
        return ConnectionState(
            isOnline: paths.main?.status == .satisfied,
            network: physical.map { $0.path.isExpensive ? .hotspot : $0.kind },
            usesVPN: first.map { FlowScope.isTunnel($0.name) } ?? false
        )
    }
}
