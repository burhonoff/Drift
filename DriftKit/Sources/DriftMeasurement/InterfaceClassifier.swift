import DriftCore
import Foundation
import SystemConfiguration

/// Отбирает физические сетевые интерфейсы и определяет их тип.
///
/// Физическим считается интерфейс, который SystemConfiguration знает как Wi-Fi или Ethernet.
/// Так отсекаются туннели, мосты и служебные `en*` (например, канал связи с подключённым iPhone).
public final class InterfaceClassifier {
    public typealias Lookup = () -> [String: NetworkKind]

    private let lookup: Lookup
    private let hotspots: () -> Set<String>
    private let retryInterval: TimeInterval
    private let now: () -> TimeInterval
    private var kinds: [String: NetworkKind] = [:]
    private var seen: Set<String> = []
    private var lastLookup: TimeInterval?

    public init(
        retryInterval: TimeInterval = 10,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        lookup: @escaping Lookup = InterfaceClassifier.systemLookup,
        hotspots: @escaping () -> Set<String> = { [] }
    ) {
        self.retryInterval = retryInterval
        self.now = now
        self.lookup = lookup
        self.hotspots = hotspots
    }

    func kinds(for names: [String]) -> [String: NetworkKind] {
        let current = Set(names)
        // Запрос стоит около 2 мс, поэтому не делаем его каждую секунду. Повторяем при изменении
        // набора интерфейсов и изредка для неопознанных: система узнаёт о новом адаптере не сразу.
        let hasUnknown = current.contains { kinds[$0] == nil }
        let isStale = lastLookup.map { now() - $0 >= retryInterval } ?? true
        if current != seen || (hasUnknown && isStale) {
            let fresh = lookup()
            // Пустой ответ означает сбой службы, а не пропажу всех адаптеров.
            if !fresh.isEmpty { kinds = fresh }
            seen = current
            lastLookup = now()
        }
        let hotspots = hotspots()
        guard !hotspots.isEmpty else { return kinds }
        return kinds.reduce(into: [:]) { $0[$1.key] = hotspots.contains($1.key) ? .hotspot : $1.value }
    }

    public static func systemLookup() -> [String: NetworkKind] {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        var result: [String: NetworkKind] = [:]
        for interface in interfaces {
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(interface) else { continue }
            if type == kSCNetworkInterfaceTypeIEEE80211 {
                result[name] = .wifi
            } else if type == kSCNetworkInterfaceTypeEthernet {
                result[name] = .ethernet
            } else if type == kSCNetworkInterfaceTypeBluetooth {
                result[name] = .hotspot
            }
        }
        return result
    }
}
