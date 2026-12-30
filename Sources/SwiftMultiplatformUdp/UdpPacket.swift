#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Musl)
import Musl
#elseif canImport(WASILibc)
import WASILibc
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
