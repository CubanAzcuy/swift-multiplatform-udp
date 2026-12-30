#if os(WASI)
/// A web page has no UDP. This is here so that code which names the socket compiles: opening one says so, and asking the network gets no
/// answer, so an app takes its other way (a typed address).
public final class UdpSocket: Sendable {
    public let port: UInt16
    private static let none = UdpError(call: "a web page can't open a UDP socket", code: 0)

    public init(port: UInt16 = 0, broadcast: Bool = false, reuse: Bool = false) throws { throw Self.none }

    public func send(_ bytes: [UInt8], to host: String, port: UInt16) throws { throw Self.none }

    public func packets(for window: Duration) -> AsyncStream<UdpPacket> { AsyncStream { $0.finish() } }

    public func close() {}

    public static func broadcastAddresses() -> [String] { [] }

    public static func ask(_ bytes: [UInt8], port: UInt16, window: Duration, hosts: [String]? = nil) -> AsyncStream<UdpPacket> {
        AsyncStream { $0.finish() }
    }
}
#endif
