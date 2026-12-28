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
