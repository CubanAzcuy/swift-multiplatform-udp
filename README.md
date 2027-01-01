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
public struct UdpPacket: Sendable, Hashable {
    public let bytes: [UInt8]
    public let host: String  // the sender, like "192.168.1.20"
    public let port: UInt16
    public init(bytes: [UInt8], host: String, port: UInt16)
}

public struct UdpError: Error, Equatable, Sendable, CustomStringConvertible {
    public let call: String  // "socket", "bind", "sendto", "address", "closed" ...
    public let code: Int32   // errno, or 0 when there is none
}

public final class UdpSocket: @unchecked Sendable {
    /// An IPv4 socket bound to `port` on every interface. Port 0 lets the system choose
    /// one. `broadcast` lets it send to broadcast addresses. `reuse` lets several
    /// sockets have the same port; which of them gets a packet sent to one address
    /// differs by system.
    public init(port: UInt16 = 0, broadcast: Bool = false, reuse: Bool = false) throws
    /// The port it is bound to.
    public var port: UInt16 { get }
    /// `host` is an IPv4 address in numbers, like "192.168.1.255". Names are not looked
    /// up.
    public func send(_ bytes: [UInt8], to host: String, port: UInt16) throws
    /// Every packet that arrives, until `window` is over, the socket is closed, the
    /// task is cancelled or the stream is let go of. Read it as it comes: of packets
    /// nobody has read yet, only the newest 1,024 are kept.
    public func packets(for window: Duration) -> AsyncStream<UdpPacket>
    /// Ends every `packets` loop and gives the socket back. Calling it again does
    /// nothing.
    public func close()

    /// The broadcast address of every network this device is on that can broadcast (not
    /// loopback), without repeats.
    public static func broadcastAddresses() -> [String]
    /// Sends `bytes` to `port` at each of `hosts` and gives every answer until `window`
    /// is over. Without `hosts`: 255.255.255.255 and `broadcastAddresses()`. Closes its
    /// socket by itself. A host that can't be reached is skipped; with nothing sent the
    /// stream is empty. An answer that came before, with the same bytes from the same
    /// sender, is left out: one server hears the question once per address.
    public static func ask(
        _ bytes: [UInt8],
        port: UInt16,
        window: Duration,
        hosts: [String]? = nil
    ) -> AsyncStream<UdpPacket>
}
```

- **IPv4 only.** Broadcast does not exist in IPv6.
- **Cancels.** Cancelling the task, or leaving the `for await` loop and letting go of the stream, stops the listening within a tenth of a second.
- **Keep packets to 1,400 bytes or less** if they have to cross a real network in one piece. Apple's systems refuse to send more than about 9,000.
- **`close()` does not wait.** With a loop still listening, the port is given back up to a tenth of a second later.
- **One thread per listening loop.** Meant for a few sockets, not hundreds at once.
- **`send` never waits.** With the system's send buffer full it throws `sendto` with EAGAIN.
- **Tried on** the Mac, Linux (Ubuntu 26.04, arm64) and a SHIELD with Android 9: the tests on the Mac and Linux, and a real broadcast answered on
  all three (on Android from `adb shell`). The tests also pass in the iPhone and Apple TV simulators, which check no permission. **Not yet** run
  inside an Android app, or on a real iPhone, iPad or Apple TV.

## Try it

`udp-ask` comes with the package:

```
swift run udp-ask selftest                          two sockets on this device talk over loopback
swift run udp-ask addresses                         this device's broadcast addresses
swift run udp-ask answer 7359                       a stand-in server for 10 seconds
swift run udp-ask "who is JellyfinServer?" 7359     asks the local network
swift run udp-ask "who is JellyfinServer?" 7359 192.168.0.99    asks that address only
```

**Nothing found?** Ask the server's address directly, as in the last line. If that finds nothing either, the server is not listening: a server in a
container answers only when its UDP port is published too (for Jellyfin `7359/udp`, or host networking), not just its web port.

## Permissions

| Platform | What a broadcast needs |
|---|---|
| iPhone, iPad | The multicast networking entitlement (`com.apple.developer.networking.multicast`), which Apple grants on request, and `NSLocalNetworkUsageDescription` in Info.plist. The user is asked once; a first `ask` made while that question is showing can come back empty, so ask again. Without the entitlement nothing is sent and nothing is found. The simulator checks none of this. |
| Apple TV | Not known, and not tried on a device. Apple's pages name iOS, iPadOS and visionOS for the entitlement, not tvOS. |
| Mac | In a sandboxed app, the network client and server entitlements. On macOS 15 and later the user is asked once about the local network; a command run from Terminal is not asked, so it proves nothing about an app. |
| Android | `android.permission.INTERNET`. An app that targets Android 17 (API 37) or later also needs `ACCESS_LOCAL_NETWORK`, which the user grants while the app runs. |
| Linux | Nothing. |

## Add it to an app

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-udp.git", branch: "main")
```

The product is `SwiftMultiplatformUdp`.

## License

Apache 2.0, see [LICENSE](LICENSE).
