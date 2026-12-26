import Darwin
import Foundation
import Network
import os

/// Измеряет время ответа сервера.
public enum Pinger {
    private static let timeout = 1.5
    private static let queue = DispatchQueue(label: "drift.ping", qos: .utility, attributes: .concurrent)

    /// Миллисекунды или `nil`, если ответа нет.
    ///
    /// Сначала обычный ping (ICMP). Рабочие сети и VPN его нередко запрещают, тогда измеряем,
    /// за сколько устанавливается соединение TCP.
    public static func measure(host: String) async -> Double? {
        let echo: Double? = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.echo(host: host)) }
        }
        if let echo { return echo }
        return Task.isCancelled ? nil : await connect(host: host)
    }

    private static func echo(host: String) -> Double? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let address = list?.pointee else { return nil }
        defer { freeaddrinfo(list) }

        // Такой сокет для ICMP не требует прав root.
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var limit = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        let token = (0..<8).map { _ in UInt8.random(in: 0...255) }
        let packet = echoRequest(token: token)
        let start = now()
        guard sendto(descriptor, packet, packet.count, 0, address.ai_addr, address.ai_addrlen) == packet.count else {
            return nil
        }
        var reply = [UInt8](repeating: 0, count: 512)
        while now() - start < timeout {
            let count = recv(descriptor, &reply, reply.count, 0)
            if count > 0, isReply(reply[..<count], token: token) { return (now() - start) * 1000 }
        }
        return nil
    }

    static func echoRequest(token: [UInt8]) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0, token[0], token[1], 0, 1] + token
        var sum = stride(from: 0, to: packet.count, by: 2).reduce(UInt32(0)) {
            $0 + UInt32(packet[$1]) << 8 + UInt32(packet[$1 + 1])
        }
        while sum >> 16 != 0 { sum = sum & 0xffff + sum >> 16 }
        let checksum = ~UInt16(sum)
        packet[2] = UInt8(checksum >> 8)
        packet[3] = UInt8(checksum & 0xff)
        return packet
    }

    /// Сокет получает и чужие ответы, свой узнаём по случайной метке в конце.
    static func isReply(_ data: ArraySlice<UInt8>, token: [UInt8]) -> Bool {
        guard let first = data.first, first >> 4 == 4 else { return false }
        let message = data.dropFirst(Int(first & 0x0f) * 4)
        return message.first == 0 && message.count == 8 + token.count && message.suffix(token.count).elementsEqual(token)
    }

    private static func connect(host: String) async -> Double? {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 443, using: .tcp)
        let start = now()
        return await withCheckedContinuation { continuation in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Double?, Never>?>(initialState: continuation)
            let finish: @Sendable (Double?) -> Void = { result in
                let continuation = pending.withLock { pending in
                    defer { pending = nil }
                    return pending
                }
                guard let continuation else { return }
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish((now() - start) * 1000)
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
}
