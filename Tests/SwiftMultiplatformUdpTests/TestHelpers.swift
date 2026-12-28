import Foundation
import SwiftMultiplatformUdp
import XCTest

let loopback = "127.0.0.1"

/// A value written by one task and read by another.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

struct TimedOut: Error {}

extension XCTestCase {
    /// Runs `operation`, but fails the test instead of hanging when it takes longer than `timeout` seconds.
    func bounded<Value: Sendable>(
        _ timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: @escaping @Sendable () async -> Value
    ) async throws -> Value {
        let done = expectation(description: "the wait ends")
        let box = Box<Value>()
        let task = Task {
            box.value = await operation()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: timeout)
        task.cancel()
        guard let value = box.value else {
            XCTFail("still waiting after \(timeout) s", file: file, line: line)
            throw TimedOut()
        }
        return value
    }

    /// The packets of `stream`, until it ends or `count` of them have arrived.
    func collect(
        _ stream: AsyncStream<UdpPacket>,
        count: Int = .max,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> [UdpPacket] {
        try await bounded(timeout, file: file, line: line) { await take(stream, count: count) }
    }
}

func take(_ stream: AsyncStream<UdpPacket>, count: Int) async -> [UdpPacket] {
    var packets: [UdpPacket] = []
    for await packet in stream {
        packets.append(packet)
        if packets.count >= count { break }
    }
    return packets
}

/// Waits for one packet and sends `answers` back to whoever sent it. Gives the packet it got.
func answerOnePacket(on socket: UdpSocket, with answers: [[UInt8]]) -> Task<UdpPacket?, Never> {
    let stream = socket.packets(for: .seconds(5))
    return Task { await answerFirst(of: stream, on: socket, with: answers) }
}

private func answerFirst(of stream: AsyncStream<UdpPacket>, on socket: UdpSocket, with answers: [[UInt8]]) async -> UdpPacket? {
    for await packet in stream {
        for answer in answers {
            do {
                try socket.send(answer, to: packet.host, port: packet.port)
            } catch {
                XCTFail("the responder could not answer: \(error)")
            }
        }
        return packet
    }
    return nil
}

/// How many file descriptors this process holds.
func openDescriptorCount() -> Int {
    (0..<4096).reduce(0) { count, descriptor in fcntl(Int32(descriptor), F_GETFD) == -1 ? count : count + 1 }
}

/// A task that reads `stream` to its end.
func startTaking(_ stream: AsyncStream<UdpPacket>) -> Task<[UdpPacket], Never> {
    Task { await take(stream, count: .max) }
}

/// A socket on `port` as soon as it can be bound, or nil when it still can't be after `limit`.
func bindWhenFree(port: UInt16, within limit: Duration) async -> UdpSocket? {
    let deadline = ContinuousClock.now + limit
    while true {
        if let socket = try? UdpSocket(port: port) { return socket }
        if ContinuousClock.now >= deadline { return nil }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

extension XCTestCase {
    /// Sends batches of 20 packets and reads each with a new loop, until one loop gets a whole batch or `limit` is over.
    /// An older loop that still listens takes some of every batch.
    func aNewLoopGetsEveryPacket(from sender: UdpSocket, to receiver: UdpSocket, within limit: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        var batch: UInt8 = 100
        while ContinuousClock.now < deadline {
            let sent: [[UInt8]] = (0..<20).map { index in [batch, UInt8(index)] }
            let stream = receiver.packets(for: .milliseconds(500))
            for bytes in sent {
                try sender.send(bytes, to: loopback, port: receiver.port)
            }
            // A packet of an earlier batch may still be queued, so read until this batch is whole or the window ends.
            let whole = try await bounded(8) { await takeAll(Set(sent), from: stream) }
            if whole { return true }
            batch &+= 1
        }
        return false
    }
}

/// Reads `stream` until every one of `wanted` has arrived. False when it ends first.
func takeAll(_ wanted: Set<[UInt8]>, from stream: AsyncStream<UdpPacket>) async -> Bool {
    var missing = wanted
    for await packet in stream {
        missing.remove(packet.bytes)
        if missing.isEmpty { return true }
    }
    return false
}

/// Sends `packet` `count` times to `port` on this device. Gives what was thrown other than a "sendto" error.
func unexpectedSendErrors(from socket: UdpSocket, to port: UInt16, packet: [UInt8], count: Int) -> [String] {
    var unexpected: [String] = []
    for _ in 0..<count {
        do {
            try socket.send(packet, to: loopback, port: port)
        } catch let error as UdpError where error.call == "sendto" {
            continue
        } catch {
            unexpected.append("\(error)")
        }
    }
    return unexpected
}

/// The number of open descriptors, once it is `target` or less, or what it still is after `limit`.
func openDescriptorCount(fallingTo target: Int, within limit: Duration) async -> Int {
    let deadline = ContinuousClock.now + limit
    var count = openDescriptorCount()
    while count > target && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
        count = openDescriptorCount()
    }
    return count
}

/// Every IPv4 interface that is up, can broadcast, is not loopback and has room for others (not /31 or /32).
func broadcastingInterfaces() -> [(address: [UInt8], netmask: [UInt8])] {
    var list: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&list) != 0 { return [] }
    defer { freeifaddrs(list) }
    var found: [(address: [UInt8], netmask: [UInt8])] = []
    var next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        let address: UnsafeMutablePointer<sockaddr>? = entry.ifa_addr
        let netmask: UnsafeMutablePointer<sockaddr>? = entry.ifa_netmask
        guard let address, let netmask, Int32(address.pointee.sa_family) == AF_INET else { continue }
        let flags = Int32(truncatingIfNeeded: entry.ifa_flags)
        guard flags & Int32(IFF_UP) != 0, flags & Int32(IFF_BROADCAST) != 0, flags & Int32(IFF_LOOPBACK) == 0 else { continue }
        let mask = ipv4Bytes(netmask)
        if mask.prefix(3) == [255, 255, 255] && mask[3] >= 254 { continue }
        found.append((ipv4Bytes(address), mask))
    }
    return found
}

/// The four bytes of the IPv4 address inside a `sockaddr`.
private func ipv4Bytes(_ pointer: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
    // The address starts after the family and the port, four bytes in.
    #if canImport(Darwin)
    // Darwin may cut a netmask short after its last byte that is not zero.
    let length = Int(pointer.pointee.sa_len)
    #else
    let length = MemoryLayout<sockaddr_in>.size
    #endif
    let raw = UnsafeRawPointer(pointer)
    return (4..<8).map { offset in offset < length ? raw.load(fromByteOffset: offset, as: UInt8.self) : 0 }
}
