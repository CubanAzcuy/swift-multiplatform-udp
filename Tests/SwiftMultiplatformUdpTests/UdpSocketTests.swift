import Foundation
import SwiftMultiplatformUdp
import XCTest

final class UdpSocketTests: XCTestCase {
    // MARK: Sending and receiving

    func testAPacketArrivesWithItsSendersAddress() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let stream = receiver.packets(for: .seconds(3))

        try sender.send([1, 2, 3, 0, 255], to: loopback, port: receiver.port)

        let packets = try await collect(stream, count: 1)
        XCTAssertEqual(packets, [UdpPacket(bytes: [1, 2, 3, 0, 255], host: loopback, port: sender.port)])
    }

    func testTwentyPacketsAllArrive() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let sent: [[UInt8]] = (0..<20).map { index in Array("packet number \(index)".utf8) }
        let stream = receiver.packets(for: .seconds(3))

        for bytes in sent {
            try sender.send(bytes, to: loopback, port: receiver.port)
        }

        let packets = try await collect(stream, count: sent.count)
        XCTAssertEqual(Set(packets.map(\.bytes)), Set(sent))
        XCTAssertEqual(packets.count, sent.count)
    }

    func testAPacketSentBeforeListeningIsQueuedAndArrives() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }

        try sender.send([42], to: loopback, port: receiver.port)

        let packets = try await collect(receiver.packets(for: .seconds(2)), count: 1)
        XCTAssertEqual(packets.map(\.bytes), [[42]])
    }

    func testAPacketOf1400BytesArrivesIntact() async throws {
        try await assertArrivesIntact((0..<1400).map { index in UInt8(index % 251) })
    }

    func testAPacketOf9000BytesIsNotCutShort() async throws {
        try await assertArrivesIntact((0..<9000).map { index in UInt8(index % 251) })
    }

    func testAnEmptyPacketArrivesAsAPacketWithNoBytes() async throws {
        try await assertArrivesIntact([])
    }

    private func assertArrivesIntact(_ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line) async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let stream = receiver.packets(for: .seconds(3))

        try sender.send(bytes, to: loopback, port: receiver.port)

        let packets = try await collect(stream, count: 1, file: file, line: line)
        XCTAssertEqual(packets.map(\.bytes), [bytes], file: file, line: line)
    }

    // MARK: Ports

    func testTheSystemChoosesADifferentPortForEachSocket() throws {
        let first = try UdpSocket()
        let second = try UdpSocket()
        defer { first.close(); second.close() }

        XCTAssertNotEqual(first.port, 0)
        XCTAssertNotEqual(second.port, 0)
        XCTAssertNotEqual(first.port, second.port)
    }

    func testBindingAPortTwiceWithoutReuseThrowsABindError() throws {
        let first = try UdpSocket()
        defer { first.close() }

        XCTAssertThrowsError(try UdpSocket(port: first.port)) { error in
            XCTAssertEqual((error as? UdpError)?.call, "bind")
            XCTAssertNotEqual((error as? UdpError)?.code, 0)
        }
    }

    func testClosingGivesThePortBack() throws {
        let first = try UdpSocket()
        let port = first.port
        first.close()

        let second = try UdpSocket(port: port)
        defer { second.close() }
        XCTAssertEqual(second.port, port)
    }

    // MARK: Windows, closing and cancelling

    func testTheWindowEndsWhenNothingArrives() async throws {
        let socket = try UdpSocket()
        defer { socket.close() }
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .milliseconds(300)), timeout: 3)

        let elapsed = clock.now - start
        XCTAssertEqual(packets, [])
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(250))
        XCTAssertLessThan(elapsed, .seconds(2))
    }

    func testAZeroWindowFinishesAtOnce() async throws {
        let socket = try UdpSocket()
        defer { socket.close() }
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .zero), timeout: 2)

        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .milliseconds(500))
    }

    func testCloseFromAnotherTaskEndsARunningLoop() async throws {
        let socket = try UdpSocket()
        let stream = socket.packets(for: .seconds(30))
        let closer = Task {
            try? await Task.sleep(for: .milliseconds(200))
            socket.close()
        }
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(stream, timeout: 3)

        await closer.value
        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .milliseconds(1200))
    }

    func testListeningOnAClosedSocketFinishesAtOnce() async throws {
        let socket = try UdpSocket()
        socket.close()
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .seconds(30)), timeout: 3)

        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .seconds(1))
    }

    func testClosingTwiceIsFineAndSendingAfterwardsThrowsClosed() throws {
        let socket = try UdpSocket()
        let port = socket.port
        socket.close()
        socket.close()

        XCTAssertThrowsError(try socket.send([1], to: loopback, port: port)) { error in
            XCTAssertEqual(error as? UdpError, UdpError(call: "closed", code: 0))
        }
    }

    func testCancellingTheListeningTaskEndsItsLoop() async throws {
        let socket = try UdpSocket()
        defer { socket.close() }
        let ended = expectation(description: "the loop ends")
        let stream = socket.packets(for: .seconds(30))
        let listener = Task {
            _ = await take(stream, count: .max)
            ended.fulfill()
        }
        try await Task.sleep(for: .milliseconds(200))

        listener.cancel()

        await fulfillment(of: [ended], timeout: 1)
    }

    func testACancelledLoopStopsTakingPackets() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let ended = expectation(description: "the loop ends")
        let listener = Task {
            _ = await take(receiver.packets(for: .seconds(30)), count: .max)
            ended.fulfill()
        }
        try await Task.sleep(for: .milliseconds(200))
        listener.cancel()
        await fulfillment(of: [ended], timeout: 1)
        try await Task.sleep(for: .milliseconds(300))

        try sender.send([7], to: loopback, port: receiver.port)
        try await Task.sleep(for: .milliseconds(200))

        let packets = try await collect(receiver.packets(for: .seconds(2)), count: 1)
        XCTAssertEqual(packets.map(\.bytes), [[7]])
    }

    func testALoopThatWasLeftStopsTakingPackets() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        try sender.send([1], to: loopback, port: receiver.port)
        let first = try await collect(receiver.packets(for: .seconds(30)), count: 1)
        XCTAssertEqual(first.map(\.bytes), [[1]])
        try await Task.sleep(for: .milliseconds(300))

        try sender.send([2], to: loopback, port: receiver.port)
        try await Task.sleep(for: .milliseconds(200))

        let second = try await collect(receiver.packets(for: .seconds(2)), count: 1)
        XCTAssertEqual(second.map(\.bytes), [[2]])
    }

    // MARK: Addresses

    func testAHostThatIsNotANumericIPv4AddressThrowsAnAddressError() throws {
        let socket = try UdpSocket()
        defer { socket.close() }

        for host in ["not an address", "", "999.1.1.1", "localhost"] {
            XCTAssertThrowsError(try socket.send([1], to: host, port: 9), "host \"\(host)\"") { error in
                XCTAssertEqual(error as? UdpError, UdpError(call: "address", code: 0), "host \"\(host)\"")
            }
        }
    }

    func testBroadcastAddressesAreDottedNumbersWithoutLoopbackOrRepeats() {
        let addresses = UdpSocket.broadcastAddresses()

        for address in addresses {
            let parts = address.split(separator: ".", omittingEmptySubsequences: false)
            XCTAssertEqual(parts.count, 4, address)
            XCTAssertTrue(parts.allSatisfy { part in UInt8(part) != nil }, address)
            XCTAssertFalse(address.hasPrefix("127."), address)
        }
        XCTAssertEqual(Set(addresses).count, addresses.count, "\(addresses)")
    }

    // MARK: Asking

    func testAskGivesTheRespondersAnswer() async throws {
        let responder = try UdpSocket()
        defer { responder.close() }
        let question = Array("who is JellyfinServer?".utf8)
        let answer = Array(#"{"Address":"http://192.168.1.20:8096","Id":"abc","Name":"Home"}"#.utf8)
        let responding = answerOnePacket(on: responder, with: [answer])

        let answers = try await collect(
            UdpSocket.ask(question, port: responder.port, window: .seconds(2), hosts: [loopback])
        )

        XCTAssertEqual(answers, [UdpPacket(bytes: answer, host: loopback, port: responder.port)])
        let asked = try await bounded(8) { await responding.value }
        XCTAssertEqual(asked?.bytes, question)
        XCTAssertEqual(asked?.host, loopback)
    }

    func testAskGivesEveryAnswer() async throws {
        let responder = try UdpSocket()
        defer { responder.close() }
        let responding = answerOnePacket(on: responder, with: [[1], [2]])

        let answers = try await collect(
            UdpSocket.ask([0], port: responder.port, window: .seconds(1), hosts: [loopback])
        )

        XCTAssertEqual(Set(answers.map(\.bytes)), [[1], [2]])
        XCTAssertEqual(answers.count, 2)
        _ = try await bounded(8) { await responding.value }
    }

    func testAskSkipsAHostItCannotReach() async throws {
        let responder = try UdpSocket()
        defer { responder.close() }
        let responding = answerOnePacket(on: responder, with: [[9]])

        let answers = try await collect(
            UdpSocket.ask([0], port: responder.port, window: .seconds(1), hosts: ["not an address", loopback])
        )

        XCTAssertEqual(answers.map(\.bytes), [[9]])
        _ = try await bounded(8) { await responding.value }
    }

    func testAskEndsWithItsWindowWhenNobodyAnswers() async throws {
        let silent = try UdpSocket()
        defer { silent.close() }
        let clock = ContinuousClock()
        let start = clock.now

        let answers = try await collect(
            UdpSocket.ask([0], port: silent.port, window: .milliseconds(300), hosts: [loopback]),
            timeout: 3
        )

        let elapsed = clock.now - start
        XCTAssertEqual(answers, [])
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(250))
        XCTAssertLessThan(elapsed, .seconds(2))
    }

    func testAskWithNoHostsIsEmptyAndEndsPromptly() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        let answers = try await collect(UdpSocket.ask([0], port: 9, window: .seconds(10), hosts: []), timeout: 12)

        XCTAssertEqual(answers, [])
        XCTAssertLessThan(clock.now - start, .seconds(1))
    }

    func testAskWithOnlyUnusableHostsIsEmpty() async throws {
        let answers = try await collect(
            UdpSocket.ask([0], port: 9, window: .seconds(1), hosts: ["not an address", "localhost"]),
            timeout: 3
        )

        XCTAssertEqual(answers, [])
    }

    // MARK: Values

    func testPacketsAreEqualWhenBytesHostAndPortAreEqual() {
        let packet = UdpPacket(bytes: [1, 2], host: loopback, port: 5)

        XCTAssertEqual(packet, UdpPacket(bytes: [1, 2], host: loopback, port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1], host: loopback, port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1, 2], host: "127.0.0.2", port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1, 2], host: loopback, port: 6))
    }

    func testAnErrorComparesByCallAndCodeAndItsDescriptionNamesTheCall() {
        let error = UdpError(call: "sendto", code: 13)

        XCTAssertEqual(error, UdpError(call: "sendto", code: 13))
        XCTAssertNotEqual(error, UdpError(call: "bind", code: 13))
        XCTAssertNotEqual(error, UdpError(call: "sendto", code: 0))
        XCTAssertTrue(error.description.contains("sendto"), error.description)
    }

    // MARK: Leaks

    func testThreeHundredSocketsInARowLeaveNoDescriptorsOpen() async throws {
        let before = openDescriptorCount()

        for index in 0..<300 {
            let socket = try UdpSocket()
            try socket.send([UInt8(index % 256)], to: loopback, port: socket.port)
            let packets = try await collect(socket.packets(for: .milliseconds(500)), count: 1)
            socket.close()
            XCTAssertEqual(packets.map(\.bytes), [[UInt8(index % 256)]])
            if packets.isEmpty { return }
        }

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertLessThan(openDescriptorCount(), before + 10)
    }

    func testAskClosesItsSocketByItself() async throws {
        let silent = try UdpSocket()
        defer { silent.close() }
        let before = openDescriptorCount()

        for _ in 0..<50 {
            _ = try await collect(UdpSocket.ask([0], port: silent.port, window: .milliseconds(10), hosts: [loopback]))
        }

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertLessThan(openDescriptorCount(), before + 10)
    }
}
