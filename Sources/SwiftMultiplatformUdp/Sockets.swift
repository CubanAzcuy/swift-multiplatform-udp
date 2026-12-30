#if !os(WASI)
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Musl)
import Musl
#endif

#if canImport(Glibc)
private let datagram = Int32(SOCK_DGRAM.rawValue)
#else
private let datagram = SOCK_DGRAM
#endif

// Android imports the interface flags as an enum, the others as plain numbers.
#if os(Android)
private let interfaceUp = UInt32(IFF_UP.rawValue)
private let interfaceBroadcasts = UInt32(IFF_BROADCAST.rawValue)
private let interfaceLoopback = UInt32(IFF_LOOPBACK.rawValue)
#else
private let interfaceUp = UInt32(IFF_UP)
private let interfaceBroadcasts = UInt32(IFF_BROADCAST)
private let interfaceLoopback = UInt32(IFF_LOOPBACK)
#endif

/// An address on every interface; set `sin_addr` for one host.
func socketAddress(port: UInt16) -> sockaddr_in {
    var address = sockaddr_in()
    #if canImport(Darwin)
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    return address
}

/// Hands `address` to a C call that takes a `sockaddr` and its length.
func withSocketAddress<Result>(_ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) -> Result) -> Result {
    withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
}

/// A bound socket and the port it got.
func openSocket(port: UInt16, broadcast: Bool, reuse: Bool) throws -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, datagram, 0)
    if fd < 0 { throw UdpError(call: "socket", code: errno) }
    do {
        if broadcast { try enable(SO_BROADCAST, on: fd) }
        if reuse {
            try enable(SO_REUSEADDR, on: fd)
            try enable(SO_REUSEPORT, on: fd)
        }
        #if canImport(Darwin)
        try enable(SO_NOSIGPIPE, on: fd)
        #endif
        var address = socketAddress(port: port)
        if withSocketAddress(&address, { bind(fd, $0, $1) }) != 0 { throw UdpError(call: "bind", code: errno) }
        let named = withSocketAddress(&address) { pointer, size in
            var size = size
            return getsockname(fd, pointer, &size)
        }
        if named != 0 { throw UdpError(call: "getsockname", code: errno) }
        return (fd, UInt16(bigEndian: address.sin_port))
    } catch {
        closeDescriptor(fd)
        throw error
    }
}

private func enable(_ option: Int32, on fd: Int32) throws {
    var on: Int32 = 1
    if setsockopt(fd, SOL_SOCKET, option, &on, socklen_t(MemoryLayout<Int32>.size)) != 0 { throw UdpError(call: "setsockopt", code: errno) }
}

/// The C `close`, under a name `UdpSocket.close()` does not hide.
func closeDescriptor(_ fd: Int32) {
    _ = close(fd)
}

/// The address in numbers, like "192.168.1.20".
func hostName(_ address: in_addr) -> String {
    var address = address
    var text = [CChar](repeating: 0, count: 16)
    return text.withUnsafeMutableBufferPointer { buffer in
        _ = inet_ntop(AF_INET, &address, buffer.baseAddress!, socklen_t(buffer.count))
        return String(cString: buffer.baseAddress!)
    }
}

/// The IPv4 address inside a `sockaddr`, in network byte order.
private func addressBits(_ pointer: UnsafeMutablePointer<sockaddr>) -> UInt32 {
    #if canImport(Darwin)
    // Darwin may cut a netmask short after its last byte that is not zero.
    let length = Int(pointer.pointee.sa_len)
    var bits: UInt32 = 0
    withUnsafeMutableBytes(of: &bits) { bytes in
        let start = MemoryLayout<sockaddr_in>.offset(of: \sockaddr_in.sin_addr)!
        let count = max(0, min(4, length - start))
        bytes.copyMemory(from: UnsafeRawBufferPointer(start: UnsafeRawPointer(pointer) + start, count: count))
    }
    return bits
    #else
    return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
    #endif
}

/// Address or not-netmask of every IPv4 interface that is up, can broadcast and is not loopback.
func interfaceBroadcastAddresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&list) != 0 { return [] }
    defer { freeifaddrs(list) }
    var found: [String] = []
    var next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        // Whether these are optional differs between the platforms' headers.
        let address: UnsafeMutablePointer<sockaddr>? = entry.ifa_addr
        let netmask: UnsafeMutablePointer<sockaddr>? = entry.ifa_netmask
        guard let address, let netmask, Int32(address.pointee.sa_family) == AF_INET else { continue }
        let flags = UInt32(truncatingIfNeeded: entry.ifa_flags)
        guard flags & interfaceUp != 0, flags & interfaceBroadcasts != 0, flags & interfaceLoopback == 0 else { continue }
        // A network of one or two addresses (/32, /31) has nobody to broadcast to.
        guard UInt32(bigEndian: addressBits(netmask)) < 0xFFFF_FFFE else { continue }
        let broadcast = hostName(in_addr(s_addr: addressBits(address) | ~addressBits(netmask)))
        if !found.contains(broadcast) { found.append(broadcast) }
    }
    return found
}
#endif
