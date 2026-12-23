// Builds production parameters but never constructs a listener or connection.
import Foundation
import Network
import Darwin
@main
struct RouteTests {
    static func main() {
        let fake = USBLink(name:"lo0", index:if_nametoindex("lo0"), address:"127.0.0.1")
        precondition(CableRoute(fake) == nil)
        print("PASS: release route rejects loopback and synthetic adapters")
        let own = IPv4Address("169.254.33.44")!
        for ip in ["169.254.1.0", "169.254.199.7", "169.254.254.255"] {
            precondition(CableRoute.usableAddress(IPv4Address(ip)!, local: own))
        }
        for ip in ["0.0.0.0", "127.0.0.1", "10.0.0.1", "169.254.33.44", "169.254.0.255",
                   "169.254.255.0", "169.253.1.1", "169.255.1.1", "224.0.0.1", "255.255.255.255"] {
            precondition(!CableRoute.usableAddress(IPv4Address(ip)!, local: own))
        }
        print("PASS: independent link-local address range, self and reserved block checks")
        let local = USBLink.available()
        guard !local.isEmpty else {
            print("SKIP: parameter check requires a recognized link")
            return
        }
        for link in local { check(link) }
    }
    static func check(_ link: USBLink) {
        guard let route = CableRoute(link), route.current else { fatalError("Scoped adapter unavailable") }
        precondition(route.destination(for:route.local) == nil)
        let example = link.address == "169.254.24.28" ? "169.254.27.33" : "169.254.24.28"
        let sample = IPv4Address(example)!
        guard let dst = route.destination(for: IPv4Address(sample.rawValue, route.nic)!) else { fatalError("No scoped destination") }
        precondition(dst.interface?.name == link.name && dst.rawValue == sample.rawValue)
        precondition(route.destination(for: sample) == nil)
        for invalid in ["10.0.0.1", "169.254.0.9", "169.254.255.3"] {
            precondition(route.destination(for: IPv4Address(IPv4Address(invalid)!.rawValue, route.nic)!) == nil)
        }
        for role: Role in [.sender,.receiver] {
            let p = route.parameters(Data(repeating: 7, count: 32), role:role)
            precondition(p.requiredInterface?.name == link.name)
            precondition(p.requiredInterface?.index == Int(link.index))
            precondition(!p.includePeerToPeer && p.preferNoProxies && p.acceptLocalOnly)
            guard case .hostPort(.ipv4(let ip),let port)? = p.requiredLocalEndpoint else { fatalError("Unbound") }
            precondition(ip.rawValue == IPv4Address(link.address)?.rawValue)
            precondition(port == (role == .sender ? .any : route.port))
            precondition(p.prohibitedInterfaceTypes?.contains(.wifi) == true)
            precondition(p.prohibitedInterfaceTypes?.contains(.cellular) == true)
        }
        print("PASS: real local adapter, scoped sender and receiver parameters (no connection)")
    }
}
