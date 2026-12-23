// Signed local adapter smoke test. No peer traffic, listening or real input.
import Foundation
import Darwin

@main
struct LocalAdapterTests {
    static func main() {
        let interfaces = USBLink.available()
        guard !interfaces.isEmpty else {
            print("SKIP: no active Apple USB NCM adapter visible in this process")
            exit(77)
        }
        print("METRIC local_ncm_interfaces \(interfaces.count) interfaces")
        for link in interfaces {
            guard let route = CableRoute(link), route.current else { fail("local route unavailable") }
            for kind in [SOCK_DGRAM, SOCK_STREAM] { bindLocal(link, kind: kind) }
        }
        print("PASS: local Apple USB NCM enumeration and transient UDP and TCP binds without listening or sending")
    }

    static func fail(_ op: String) -> Never {
        print("FAIL: \(op) errno \(errno)")
        exit(1)
    }

    static func bindLocal(_ link: USBLink, kind: Int32) {
        let fd = socket(AF_INET, kind, 0)
        guard fd >= 0 else { fail("socket") }
        defer { close(fd) }
        var index = link.index
        var enabled: Int32 = 1
        let size = socklen_t(MemoryLayout<UInt32>.size)
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, size) == 0 else { fail("IP_BOUND_IF") }
        if kind == SOCK_DGRAM {
            guard setsockopt(fd, IPPROTO_IP, IP_PKTINFO, &enabled, size) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enabled, size) == 0 else { fail("UDP options") }
        }
        var endpoint = sockaddr_in()
        endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        endpoint.sin_family = sa_family_t(AF_INET)
        endpoint.sin_addr.s_addr = inet_addr(link.address)
        // A zero port allocates a temporary port and cannot steal an app's active port.
        var length = socklen_t(endpoint.sin_len)
        let result = withUnsafeMutablePointer(to: &endpoint) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                Darwin.bind(fd, addr, length) == 0 && getsockname(fd, addr, &length) == 0
            }
        }
        guard result, endpoint.sin_port > 0, endpoint.sin_addr.s_addr == inet_addr(link.address) else {
            fail("local address or port")
        }
        var observed: UInt32 = 0
        var n = size
        guard getsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &observed, &n) == 0, observed == index else {
            fail("bound interface")
        }
    }
}
