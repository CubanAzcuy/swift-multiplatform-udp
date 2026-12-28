import SwiftMultiplatformUdp

// Tries the library for real, from a terminal or `adb shell`:
//   udp-ask selftest                       two sockets on this device talk over loopback
//   udp-ask addresses                      the broadcast addresses of this device
//   udp-ask answer 7359                    answers every packet on that port for 10 seconds, to stand in for a server
//   udp-ask "who is JellyfinServer?" 7359  asks the local network and prints every answer for 3 seconds
//   udp-ask "who is JellyfinServer?" 7359 192.168.0.99   asks that address only

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "selftest" {
    let a = try UdpSocket(), b = try UdpSocket()
    try a.send(Array("ping".utf8), to: "127.0.0.1", port: b.port)
    var got: UdpPacket?
    for await packet in b.packets(for: .seconds(2)) {
        got = packet
        break
    }
    let good = got == UdpPacket(bytes: Array("ping".utf8), host: "127.0.0.1", port: a.port)
    print(good ? "selftest ok: ports \(a.port) and \(b.port)" : "selftest FAILED: got \(String(describing: got))")
    a.close()
    b.close()
} else if arguments.first == "addresses" {
    print(UdpSocket.broadcastAddresses())
} else if arguments.first == "answer", arguments.count >= 2, let port = UInt16(arguments[1]) {
    let server = try UdpSocket(port: port, reuse: true)
    for await question in server.packets(for: .seconds(10)) {
        print("asked by \(question.host):\(question.port)  \(String(decoding: question.bytes, as: UTF8.self))")
        try? server.send(Array("answer from port \(port)".utf8), to: question.host, port: question.port)
    }
} else if arguments.count >= 2, let port = UInt16(arguments[1]) {
    var answers = 0
    let hosts = arguments.count > 2 ? Array(arguments.dropFirst(2)) : nil
    for await answer in UdpSocket.ask(Array(arguments[0].utf8), port: port, window: .seconds(3), hosts: hosts) {
        answers += 1
        print("\(answer.host):\(answer.port)  \(String(decoding: answer.bytes, as: UTF8.self))")
    }
    print("\(answers) answers")
} else {
    print("udp-ask selftest | addresses | answer PORT | TEXT PORT [HOST...]")
}
