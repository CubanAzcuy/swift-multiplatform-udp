# Swift Multiplatform UDP

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

UDP packets in Swift, the same code on iPhone, iPad, Mac, Apple TV, Android and Linux. It calls the POSIX socket functions directly: no Foundation, no
other library.

> [!WARNING]
> **Vibe coded and highly experimental.** Almost all of this code was written by AI, directed by one person. It is not ready for real products:
> expect bugs, missing parts and changes that break your code without notice.

```swift
import SwiftMultiplatformUdp

// Who on this network is a Jellyfin server?
for await answer in UdpSocket.ask(Array("who is JellyfinServer?".utf8), port: 7359, window: .seconds(3)) {
    print(answer.host, String(decoding: answer.bytes, as: UTF8.self))
}
```

## What is in it

```swift
public struct UdpPacket: Sendable, Equatable {
    public let bytes: [UInt8]
    public let host: String        // the sender, like "192.168.1.20"
    public let port: UInt16
    public init(bytes: [UInt8], host: String, port: UInt16)
}

public struct UdpError: Error, Equatable, Sendable, CustomStringConvertible {
    public let call: String        // "socket", "bind", "sendto", "address", "closed" ...
    public let code: Int32         // errno, or 0 when there is none
}

public final class UdpSocket: @unchecked Sendable {
    /// An IPv4 socket bound to `port` on every interface. Port 0 lets the system choose one.
    public init(port: UInt16 = 0, broadcast: Bool = false, reuse: Bool = false) throws
    /// The port it is bound to.
    public var port: UInt16 { get }
    /// `host` is an IPv4 address in numbers, like "192.168.1.255". Names are not looked up.
    public func send(_ bytes: [UInt8], to host: String, port: UInt16) throws
    /// Every packet that arrives, until `window` is over, the socket is closed or the loop is left.
    public func packets(for window: Duration) -> AsyncStream<UdpPacket>
    /// Ends every `packets` loop and gives the socket back. Calling it again does nothing.
    public func close()

    /// The broadcast address of every network this device is on that can broadcast (not loopback), without repeats.
    public static func broadcastAddresses() -> [String]
    /// Sends `bytes` to `port` at each of `hosts` and gives every answer until `window` is over. Without `hosts`: 255.255.255.255 and
    /// `broadcastAddresses()`. Closes its socket by itself. A host that can't be reached is skipped; with nothing sent the stream is empty.
    public static func ask(_ bytes: [UInt8], port: UInt16, window: Duration, hosts: [String]? = nil) -> AsyncStream<UdpPacket>
}
```

- **IPv4 only.** Broadcast does not exist in IPv6.
- **Cancels.** Cancelling the task, or leaving the `for await` loop and letting go of the stream, stops the listening within a tenth of a second.
- **Keep packets to 1,400 bytes or less** if they have to cross a real network in one piece. Apple's systems refuse to send more than about 9,000.
- **`close()` does not wait.** With a loop still listening, the port is given back up to a tenth of a second later.
- **One thread per listening loop.** Meant for a few sockets, not hundreds at once.
- **Not yet run on Linux or on an Android device.** The tests run on the Mac; the Android build compiles.

## Permissions

| Platform | What a broadcast needs |
|---|---|
| iPhone, iPad, Apple TV | The multicast networking entitlement (`com.apple.developer.networking.multicast`), which Apple grants on request, and `NSLocalNetworkUsageDescription` in Info.plist. The user is asked once. Without them nothing is sent and nothing is found. |
| Mac | In a sandboxed app, the network client and server entitlements. On macOS 15 and later the user is asked once about the local network. |
| Android | `android.permission.INTERNET`. |
| Linux | Nothing. |

## Add it to an app

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-udp.git", branch: "main")
```

The product is `SwiftMultiplatformUdp`.

## License

Apache 2.0, see [LICENSE](LICENSE).
