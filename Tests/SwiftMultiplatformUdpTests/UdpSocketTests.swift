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

    func testClosingASocketWithNoListenerGivesThePortBackAtOnce() throws {
        // Another process may take the freed port, so one failure with one port proves nothing: try a few ports.
        var rebound = false
        for _ in 0..<5 where !rebound {
            let first = try UdpSocket()
            let port = first.port
            first.close()
            if let second = try? UdpSocket(port: port) {
                XCTAssertEqual(second.port, port)
                second.close()
                rebound = true
            }
        }

        XCTAssertTrue(rebound, "none of five ports could be bound again right after close")
    }

    func testClosingASocketWithAListeningLoopGivesThePortBackSoonAfter() async throws {
        let first = try UdpSocket()
        let port = first.port
        let listener = startTaking(first.packets(for: .seconds(30)))
        try await Task.sleep(for: .milliseconds(200))

        first.close()

        let second = await bindWhenFree(port: port, within: .seconds(2))
        defer { second?.close() }
        XCTAssertEqual(second?.port, port, "the port was not given back within 2 s")
        _ = try await bounded(8) { await listener.value }
    }

    // MARK: Windows, closing and cancelling

    func testTheWindowEndsWhenNothingArrives() async throws {
        let socket = try UdpSocket()
        defer { socket.close() }
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .milliseconds(300)))

        let elapsed = clock.now - start
        XCTAssertEqual(packets, [])
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(250))
        XCTAssertLessThan(elapsed, .seconds(5))
    }

    func testAZeroWindowFinishesAtOnce() async throws {
        let socket = try UdpSocket()
        defer { socket.close() }
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .zero))

        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .seconds(5))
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

        let packets = try await collect(stream)

        await closer.value
        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .seconds(5))
    }

    func testListeningOnAClosedSocketFinishesAtOnce() async throws {
        let socket = try UdpSocket()
        socket.close()
        let clock = ContinuousClock()
        let start = clock.now

        let packets = try await collect(socket.packets(for: .seconds(30)))

        XCTAssertEqual(packets, [])
        XCTAssertLessThan(clock.now - start, .seconds(5))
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

        await fulfillment(of: [ended], timeout: 5)
    }

    func testACancelledLoopStopsTakingPackets() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let listener = startTaking(receiver.packets(for: .seconds(30)))
        try await Task.sleep(for: .milliseconds(200))

        listener.cancel()
        _ = try await bounded(5) { await listener.value }

        let allArrived = try await aNewLoopGetsEveryPacket(from: sender, to: receiver, within: .seconds(5))
        XCTAssertTrue(allArrived, "the cancelled loop was still taking packets after 5 s")
    }

    func testALoopThatWasLeftStopsTakingPackets() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        try sender.send([1], to: loopback, port: receiver.port)
        let first = try await collect(receiver.packets(for: .seconds(30)), count: 1)
        XCTAssertEqual(first.map(\.bytes), [[1]])

        let allArrived = try await aNewLoopGetsEveryPacket(from: sender, to: receiver, within: .seconds(5))
        XCTAssertTrue(allArrived, "the loop that was left was still taking packets after 5 s")
    }

    // MARK: Repeats, unread packets and sending without waiting

    func testAPlainLoopGivesThreeIdenticalPacketsAsThree() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let stream = receiver.packets(for: .seconds(5))

        for _ in 0..<3 {
            try sender.send([5, 5], to: loopback, port: receiver.port)
        }

        let packets = try await collect(stream, count: 3)
        XCTAssertEqual(packets, Array(repeating: UdpPacket(bytes: [5, 5], host: loopback, port: sender.port), count: 3))
    }

    func testOfUnreadPacketsOnlyTheNewest1024AreKept() async throws {
        let sender = try UdpSocket()
        let receiver = try UdpSocket()
        defer { sender.close(); receiver.close() }
        let stream = receiver.packets(for: .seconds(60))
        let total = 1100

        for number in 0..<total {
            try sender.send([UInt8(number >> 8), UInt8(number & 0xFF)], to: loopback, port: receiver.port)
            if number % 50 == 49 { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await Task.sleep(for: .seconds(1))
        // Ends the loop; what it already holds can still be read.
        receiver.close()

        let numbers = try await collect(stream).map { packet in Int(packet.bytes[0]) << 8 | Int(packet.bytes[1]) }
        XCTAssertLessThanOrEqual(numbers.count, 1024)
        XCTAssertGreaterThan(numbers.count, 0)
        XCTAssertEqual(numbers.max(), total - 1)
    }

    func testSendingToASocketNobodyReadsNeverWaits() async throws {
        let sender = try UdpSocket()
        let unread = try UdpSocket()
        defer { sender.close(); unread.close() }
        let port = unread.port
        let clock = ContinuousClock()
        let start = clock.now

        let unexpected = try await bounded(10) {
            unexpectedSendErrors(from: sender, to: port, packet: [UInt8](repeating: 7, count: 1400), count: 2000)
        }

        XCTAssertLessThan(clock.now - start, .seconds(5))
        XCTAssertEqual(unexpected, [])
    }

    // MARK: Ports shared with reuse

    func testTwoSocketsWithReuseCanHaveTheSamePort() throws {
        let first = try UdpSocket(reuse: true)
        defer { first.close() }

        let second = try UdpSocket(port: first.port, reuse: true)
        defer { second.close() }

        XCTAssertEqual(second.port, first.port)
    }

    func testASecondSocketWithoutReuseCannotTakeAReusablePort() throws {
        let first = try UdpSocket(reuse: true)
        defer { first.close() }

        XCTAssertThrowsError(try UdpSocket(port: first.port)) { error in
            XCTAssertEqual((error as? UdpError)?.call, "bind")
        }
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
        XCTAssertFalse(addresses.contains("255.255.255.255"), "\(addresses)")
    }

    func testAMachineWithABroadcastingInterfaceHasItsBroadcastAddress() throws {
        let interfaces = broadcastingInterfaces()
        try XCTSkipIf(interfaces.isEmpty, "no IPv4 interface here can broadcast")

        let addresses = UdpSocket.broadcastAddresses()

        XCTAssertFalse(addresses.isEmpty)
        for interface in interfaces {
            let own = interface.address.map(String.init).joined(separator: ".")
            XCTAssertFalse(addresses.contains(own), "\(own) is an interface's own address: \(addresses)")
            if interface.netmask == [255, 255, 255, 0] {
                let expected = (interface.address.prefix(3) + [255]).map(String.init).joined(separator: ".")
                XCTAssertTrue(addresses.contains(expected), "\(expected) is missing from \(addresses)")
            }
        }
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
            UdpSocket.ask([0], port: silent.port, window: .milliseconds(300), hosts: [loopback])
        )

        let elapsed = clock.now - start
        XCTAssertEqual(answers, [])
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(250))
        XCTAssertLessThan(elapsed, .seconds(5))
    }

    func testAskWithNoHostsIsEmptyAndEndsPromptly() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        let answers = try await collect(UdpSocket.ask([0], port: 9, window: .seconds(10), hosts: []), timeout: 12)

        XCTAssertEqual(answers, [])
        XCTAssertLessThan(clock.now - start, .seconds(5))
    }

    func testAskWithOnlyUnusableHostsIsEmpty() async throws {
        let answers = try await collect(
            UdpSocket.ask([0], port: 9, window: .seconds(1), hosts: ["not an address", "localhost"]),
            timeout: 3
        )

        XCTAssertEqual(answers, [])
    }

    func testAskLeavesOutARepeatOfTheSameBytesFromTheSameSender() async throws {
        let responder = try UdpSocket()
        defer { responder.close() }
        let responding = answerOnePacket(on: responder, with: [[4, 2], [4, 2], [4, 2]])

        let answers = try await collect(
            UdpSocket.ask([0], port: responder.port, window: .seconds(1), hosts: [loopback])
        )

        XCTAssertEqual(answers, [UdpPacket(bytes: [4, 2], host: loopback, port: responder.port)])
        _ = try await bounded(8) { await responding.value }
    }

    func testAskGivesEachDifferentAnswerFromOneSenderOnce() async throws {
        let responder = try UdpSocket()
        defer { responder.close() }
        let responding = answerOnePacket(on: responder, with: [[1], [2], [1], [3], [2]])

        let answers = try await collect(
            UdpSocket.ask([0], port: responder.port, window: .seconds(1), hosts: [loopback])
        )

        XCTAssertEqual(answers.map(\.bytes).sorted { $0.lexicographicallyPrecedes($1) }, [[1], [2], [3]])
        _ = try await bounded(8) { await responding.value }
    }

    // MARK: Values

    func testPacketsAreEqualWhenBytesHostAndPortAreEqual() {
        let packet = UdpPacket(bytes: [1, 2], host: loopback, port: 5)

        XCTAssertEqual(packet, UdpPacket(bytes: [1, 2], host: loopback, port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1], host: loopback, port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1, 2], host: "127.0.0.2", port: 5))
        XCTAssertNotEqual(packet, UdpPacket(bytes: [1, 2], host: loopback, port: 6))
    }

    func testEqualPacketsCollapseInASet() {
        let packets: Set<UdpPacket> = [
            UdpPacket(bytes: [1], host: loopback, port: 5),
            UdpPacket(bytes: [1], host: loopback, port: 5),
            UdpPacket(bytes: [2], host: loopback, port: 5),
        ]

        XCTAssertEqual(packets.count, 2)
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

        let after = await openDescriptorCount(fallingTo: before + 9, within: .seconds(2))
        XCTAssertLessThan(after, before + 10)
    }

    func testAskClosesItsSocketByItself() async throws {
        let silent = try UdpSocket()
        defer { silent.close() }
        let before = openDescriptorCount()

        for _ in 0..<50 {
            _ = try await collect(UdpSocket.ask([0], port: silent.port, window: .milliseconds(10), hosts: [loopback]))
        }

        let after = await openDescriptorCount(fallingTo: before + 9, within: .seconds(2))
        XCTAssertLessThan(after, before + 10)
    }

    func testAnAskThatIsCancelledEarlyGivesItsDescriptorBack() async throws {
        let silent = try UdpSocket()
        defer { silent.close() }
        // Whatever the first ask makes the process open for good is open before counting.
        _ = try await collect(UdpSocket.ask([0], port: silent.port, window: .milliseconds(10), hosts: [loopback]))
        let before = openDescriptorCount()

        let listeners = (0..<20).map { _ in
            startTaking(UdpSocket.ask([0], port: silent.port, window: .seconds(30), hosts: [loopback]))
        }
        XCTAssertGreaterThanOrEqual(openDescriptorCount(), before + 20)
        try await Task.sleep(for: .milliseconds(100))
        for listener in listeners {
            listener.cancel()
        }
        for listener in listeners {
            _ = try await bounded(5) { await listener.value }
        }

        let after = await openDescriptorCount(fallingTo: before, within: .seconds(2))
        XCTAssertLessThanOrEqual(after, before)
    }

    func testAnAskThatIsNeverReadGivesItsDescriptorBackWhenReleased() async throws {
        let silent = try UdpSocket()
        defer { silent.close() }
        _ = try await collect(UdpSocket.ask([0], port: silent.port, window: .milliseconds(10), hosts: [loopback]))
        let before = openDescriptorCount()

        var streams = (0..<20).map { _ in
            UdpSocket.ask([0], port: silent.port, window: .seconds(30), hosts: [loopback])
        }
        XCTAssertGreaterThanOrEqual(openDescriptorCount(), before + 20)
        streams.removeAll()

        let after = await openDescriptorCount(fallingTo: before, within: .seconds(2))
        XCTAssertLessThanOrEqual(after, before)
    }
}
