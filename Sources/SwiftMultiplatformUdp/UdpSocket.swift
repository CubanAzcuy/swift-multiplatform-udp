import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Musl)
import Musl
#endif

/// One packet that arrived.
public struct UdpPacket: Sendable, Hashable {
    public let bytes: [UInt8]
    /// The sender's address, like "192.168.1.20".
    public let host: String
    public let port: UInt16

    public init(bytes: [UInt8], host: String, port: UInt16) {
        self.bytes = bytes
        self.host = host
        self.port = port
    }
}

/// A socket call that failed.
public struct UdpError: Error, Equatable, Sendable, CustomStringConvertible {
    public let call: String
    /// errno, or 0 when there is none.
    public let code: Int32

    public init(call: String, code: Int32) {
        self.call = call
        self.code = code
    }

    public var description: String {
        code == 0 ? call : "\(call) failed: \(String(cString: strerror(code))) (\(code))"
    }
}

/// An IPv4 UDP socket.
// Shared across threads: `lock` guards `closed`, `listeners` and every use of `fd` that could overlap closing it.
public final class UdpSocket: @unchecked Sendable {
    /// The port it is bound to.
    public let port: UInt16
    private let fd: Int32
    private let lock = DispatchSemaphore(value: 1)
    private var closed = false
    private var listeners = 0

    /// An IPv4 socket bound to `port` on every interface. Port 0 lets the system choose one.
    public init(port: UInt16 = 0, broadcast: Bool = false, reuse: Bool = false) throws {
        let opened = try openSocket(port: port, broadcast: broadcast, reuse: reuse)
        fd = opened.fd
        self.port = opened.port
    }

    deinit {
        close()
    }

    /// `host` is an IPv4 address in numbers, like "192.168.1.255". Names are not looked up.
    public func send(_ bytes: [UInt8], to host: String, port: UInt16) throws {
        var address = socketAddress(port: port)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw UdpError(call: "address", code: 0) }
        lock.wait()
        defer { lock.signal() }
        guard !closed else { throw UdpError(call: "closed", code: 0) }
        // Android wants a pointer even for an empty packet, and an empty array may have none.
        let readable: [UInt8] = bytes.isEmpty ? [0] : bytes
        // Never waits for room while it holds the lock: a full send buffer is an error to the caller.
        let sent = readable.withUnsafeBytes { buffer in
            withSocketAddress(&address) { sendto(fd, buffer.baseAddress!, bytes.count, Int32(MSG_DONTWAIT), $0, $1) }
        }
        if sent < 0 { throw UdpError(call: "sendto", code: errno) }
    }

    /// Every packet that arrives, until `window` is over, the socket is closed, the task is cancelled or the stream is let go of.
    /// Read it as it comes: of packets nobody has read yet, only the newest 1,024 are kept.
    public func packets(for window: Duration) -> AsyncStream<UdpPacket> {
        packets(for: window, forAsk: false)
    }

    /// Ends every `packets` loop and gives the socket back. Calling it again does nothing.
    public func close() {
        lock.wait()
        defer { lock.signal() }
        if closed { return }
        closed = true
        // With a loop still polling, the last one to leave closes it, so its number can't be reused under it.
        if listeners == 0 { closeDescriptor(fd) }
    }

    /// The broadcast address of every network this device is on that can broadcast (not loopback), without repeats.
    public static func broadcastAddresses() -> [String] {
        interfaceBroadcastAddresses()
    }

    /// Sends `bytes` to `port` at each of `hosts` and gives every answer until `window` is over. Without `hosts`: 255.255.255.255 and
    /// `broadcastAddresses()`. Closes its socket by itself. A host that can't be reached is skipped; with nothing sent the stream is empty.
    /// An answer that came before, with the same bytes from the same sender, is left out: one server hears the question once per address.
    public static func ask(_ bytes: [UInt8], port: UInt16, window: Duration, hosts: [String]? = nil) -> AsyncStream<UdpPacket> {
        guard let socket = try? UdpSocket(broadcast: true) else { return AsyncStream { $0.finish() } }
        var asked: Set<String> = []
        var sent = false
        for host in hosts ?? ["255.255.255.255"] + broadcastAddresses() where asked.insert(host).inserted {
            if (try? socket.send(bytes, to: host, port: port)) != nil { sent = true }
        }
        guard sent else {
            socket.close()
            return AsyncStream { $0.finish() }
        }
        return socket.packets(for: window, forAsk: true)
    }

    private func packets(for window: Duration, forAsk: Bool) -> AsyncStream<UdpPacket> {
        let left = StopFlag()
        let (received, continuation) = AsyncStream<UdpPacket>.makeStream(bufferingPolicy: .bufferingNewest(1024))
        lock.wait()
        defer { lock.signal() }
        guard !closed else {
            continuation.finish()
            return received
        }
        listeners += 1
        continuation.onTermination = { _ in left.set() }
        let end = ContinuousClock.now + window
        // The thread keeps the socket alive for as long as somebody listens.
        DispatchQueue(label: "SwiftMultiplatformUdp").async {
            self.receive(until: end, left: left, unique: forAsk, into: continuation)
            self.stopListening(thenClose: forAsk)
            continuation.finish()
        }
        // The continuation keeps `received` alive, so leaving the loop is seen by the reader being released instead.
        let reader = PacketReader(received, left: left)
        return AsyncStream(unfolding: { await reader.next() })
    }

    private func receive(until end: ContinuousClock.Instant, left: StopFlag, unique: Bool, into continuation: AsyncStream<UdpPacket>.Continuation) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var seen: Set<UdpPacket> = []
        while !left.isSet && !isClosed {
            let remaining = end - ContinuousClock.now
            if remaining <= .zero { return }
            let milliseconds = remaining < .milliseconds(100) ? Int32(remaining.components.attoseconds / 1_000_000_000_000_000) + 1 : 100
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, milliseconds)
            // A socket that is broken for good would otherwise answer at once, again and again, until the window ends.
            if ready < 0 && errno != EINTR { return }
            if ready <= 0 { continue }
            if Int32(waiting.revents) & Int32(POLLNVAL) != 0 { return }
            var sender = socketAddress(port: 0)
            var failure: Int32 = 0
            var named: socklen_t = 0
            // Never blocks: another loop on this socket may have taken the packet already.
            let count = buffer.withUnsafeMutableBytes { bytes in
                withSocketAddress(&sender) { address, length in
                    var length = length
                    let count = recvfrom(fd, bytes.baseAddress!, bytes.count, Int32(MSG_DONTWAIT), address, &length)
                    if count < 0 { failure = errno }
                    named = length
                    return count
                }
            }
            if count < 0 && (failure == EAGAIN || failure == EWOULDBLOCK || failure == EINTR) { continue }
            // An error, or nothing from nobody: the system took the socket away.
            if count < 0 || (count == 0 && named == 0) { return }
            let packet = UdpPacket(bytes: Array(buffer[0..<Int(count)]), host: hostName(sender.sin_addr), port: UInt16(bigEndian: sender.sin_port))
            if unique && !seen.insert(packet).inserted { continue }
            continuation.yield(packet)
        }
    }

    private var isClosed: Bool {
        lock.wait()
        defer { lock.signal() }
        return closed
    }

    private func stopListening(thenClose: Bool) {
        lock.wait()
        defer { lock.signal() }
        listeners -= 1
        if thenClose { closed = true }
        if closed && listeners == 0 { closeDescriptor(fd) }
    }
}

// Shared across threads: `lock` guards `value`.
private final class StopFlag: @unchecked Sendable {
    private let lock = DispatchSemaphore(value: 1)
    private var value = false

    var isSet: Bool {
        lock.wait()
        defer { lock.signal() }
        return value
    }

    func set() {
        lock.wait()
        defer { lock.signal() }
        value = true
    }
}

// Shared across threads: it only holds constants. Released with the caller's stream, which stops the receiving thread.
private final class PacketReader: @unchecked Sendable {
    private let received: AsyncStream<UdpPacket>
    private let left: StopFlag

    init(_ received: AsyncStream<UdpPacket>, left: StopFlag) {
        self.received = received
        self.left = left
    }

    deinit {
        left.set()
    }

    func next() async -> UdpPacket? {
        var iterator = received.makeAsyncIterator()
        return await iterator.next()
    }
}
