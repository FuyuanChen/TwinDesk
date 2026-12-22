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
        let local = USBLink.available()
        guard local.count == 1 else {
            print("SKIP: parameter check requires exactly one recognized link")
            return
        }
        let link = local[0]
        guard let route = CableRoute(link), route.current else { fatalError("Scoped adapter unavailable") }
        let own = Invitation(address:link.address)!
        precondition(route.destination(for:own) == nil)
        let example = link.address == "169.254.24.28" ? "169.254.27.33" : "169.254.24.28"
        let sample = Invitation(address:example)!
        guard let dst = route.destination(for:sample) else { fatalError("No scoped destination") }
        precondition(dst.interface?.name == link.name && dst.rawValue == IPv4Address(example)?.rawValue)
        for role:Role in [.sender,.receiver] {
            let p = route.parameters(role == .sender ? sample : own,role:role)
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
