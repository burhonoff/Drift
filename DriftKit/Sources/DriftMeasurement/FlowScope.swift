import Darwin

/// Определяет по адресам, куда идёт соединение: в интернет, в локальную сеть или в туннель.
/// Адреса используются только здесь и нигде не сохраняются.
struct FlowScope {
    /// Служебные порты, которые работают только внутри локальной сети:
    /// DHCP, NetBIOS, SSDP, mDNS, LLMNR.
    private static let localPorts: Set<Substring> = ["67", "68", "137", "138", "1900", "5353", "5355"]
    private static let tunnelPrefixes = ["utun", "ipsec", "ppp", "tun", "tap", "gif", "stf"]

    private enum Remote {
        case linkLocal
        case privateNetwork
        case other
    }

    private let remote: Remote

    init(local: ArraySlice<UInt8>, remote: ArraySlice<UInt8>) {
        let (address, _) = Self.split(remote)
        if address == "*" || address.isEmpty {
            // Собеседник не указан: это сокет, который говорит со многими адресами.
            self.remote = Self.localPorts.contains(Self.split(local).port) ? .linkLocal : .other
        } else {
            self.remote = Self.classify(address)
        }
    }

    static func isTunnel(_ interface: String) -> Bool { tunnelPrefixes.contains(where: interface.hasPrefix) }

    func path(interface: String) -> FlowPath {
        if interface.isEmpty { return .unknown }
        if interface.hasPrefix("en") {
            return .physical(interface: interface, isLocal: remote != .other)
        }
        if Self.isTunnel(interface) {
            // Адрес вида fe80:: в туннеле — это связь между устройствами Apple, а не VPN.
            // Частные адреса, наоборот, обычны для рабочей сети за VPN.
            return remote == .linkLocal ? .ignored : .tunnel
        }
        return .ignored
    }

    /// IPv4 отделяет порт двоеточием, IPv6 — точкой.
    private static func split(_ endpoint: ArraySlice<UInt8>) -> (address: String, port: Substring) {
        let text = String(decoding: endpoint, as: UTF8.self)
        let isIPv4 = text.filter { $0 == ":" }.count == 1
        guard let separator = text.lastIndex(of: isIPv4 ? ":" : ".") else { return (text, "") }
        return (String(text[..<separator]), text[text.index(after: separator)...])
    }

    private static func classify(_ address: String) -> Remote {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return classify(v4: UInt32(bigEndian: v4.s_addr)) }

        var v6 = in6_addr()
        let bare = address.prefix { $0 != "%" }
        guard inet_pton(AF_INET6, String(bare), &v6) == 1 else { return .other }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return classify(v4: bytes[12...].reduce(0) { $0 << 8 | UInt32($1) })
        }
        if bytes[0] == 0xff || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80) { return .linkLocal }
        return bytes[0] & 0xfe == 0xfc ? .privateNetwork : .other
    }

    private static func classify(v4 address: UInt32) -> Remote {
        switch address {
        case 0xa9fe_0000...0xa9fe_ffff, 0xe000_0000...0xefff_ffff, 0xffff_ffff: .linkLocal
        case 0x0a00_0000...0x0aff_ffff, 0xac10_0000...0xac1f_ffff, 0xc0a8_0000...0xc0a8_ffff: .privateNetwork
        default: .other
        }
    }
}
