// Synthetic public keys and loopback only. No real USB interface or TCP.
import Darwin
import Foundation
import Network

@main
struct DiscoveryTests {
    static let route = CableRoute.loopback(UInt16.random(in: 30000...40000))
    static let keyA = Data(repeating: 1, count: 32)
    static let keyB = Data(repeating: 2, count: 32)
    static let b = Discovery(route: route, role: .receiver, publicKey: keyB)
    static let client = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    static var requests = 0

    static func fail(_ message: String) { print("FAIL:", message); exit(1) }

    static func write(_ data: Data) {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        target.sin_port = route.port.rawValue.bigEndian
        let length = withUnsafePointer(to: &target) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                data.withUnsafeBytes { sendto(client, $0.baseAddress, $0.count, 0, p, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        precondition(length == data.count)
    }

    static func expectReply(_ expected: Bool) {
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = recv(client, &bytes, bytes.count, MSG_DONTWAIT)
        if expected {
            precondition(count == Discovery.reply.count + 64 && Data(bytes.prefix(count)) == Discovery.reply + keyA + keyB)
        } else {
            precondition(count == -1 && errno == EAGAIN)
        }
    }

    static func main() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { fail("timeout") }
        DispatchQueue.main.async {
            b.start(found: { ip, key in
                requests += 1
                precondition(ip.rawValue == IPv4Address.loopback.rawValue && key == keyA)
            }, failed: fail)
            let packet = Discovery.request + keyA
            write(Data(packet.dropLast()))
            write(packet + Data([1]))
            write(Discovery.reply + keyA)
            write(Data("TDS0?".utf8) + keyA)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                precondition(requests == 0)
                expectReply(false)
                write(packet)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    precondition(requests == 1)
                    expectReply(false)
                    b.readyToReply()
                    write(Discovery.request + keyB)
                    write(packet)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        expectReply(true)
                        expectReply(true)
                        expectReply(false)
                        precondition(requests == 1)
                        b.stop()
                        close(client)
                        print("PASS: invalid packets, deferred reply, peer lock and duplicate requests")
                        roundTrip()
                    }
                }
            }
        }
        dispatchMain()
    }

    static func roundTrip() {
        let route = CableRoute.loopback(UInt16.random(in: 40001...45000))
        let a = Discovery(route: route, role: .sender, publicKey: keyA)
        let b = Discovery(route: route, role: .receiver, publicKey: keyB)
        var sent = 0, received = 0
        a.start(found: { ip, key in
            precondition(ip.interface?.index == route.nic.index && key == keyB)
            sent += 1
        }, failed: fail)
        // B starts after A's first datagram has been lost.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            b.start(found: { ip, key in
                precondition(ip.interface?.index == route.nic.index && key == keyA)
                received += 1
                b.readyToReply()
            }, failed: fail)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            precondition(sent == 1 && received == 1)
            a.stop()
            b.stop()
            print("PASS: scoped UDP loopback, automatic retries and single delivery")
            replaceListener()
        }
    }

    // A receiver can switch from an automatic probe to manual pairing in
    // one main-queue turn. The old read source closes its descriptor later.
    static func replaceListener() {
        let first = Discovery(route: route, role: .receiver, publicKey: keyA, reconnecting: true)
        let second = Discovery(route: route, role: .receiver, publicKey: keyB)
        let third = Discovery(route: route, role: .receiver, publicKey: keyA)
        let sender = Discovery(route: route, role: .sender, publicKey: keyA)
        var replies = 0, rejected = 0
        first.start(found: { _, _ in fail("stale listener") }, failed: fail)
        first.stop()
        second.start(found: { _, _ in second.readyToReply() }, failed: fail)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            third.start(found: { _, _ in fail("listener preemption") }, failed: { _ in rejected += 1 })
            sender.start(found: { _, key in
                precondition(key == keyB)
                replies += 1
            }, failed: fail)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            precondition(replies == 1 && rejected == 1)
            sender.stop()
            third.stop()
            second.stop()
            print("PASS: immediate receiver restart, bounded bind retries and no listener preemption")
            exit(0)
        }
    }
}
