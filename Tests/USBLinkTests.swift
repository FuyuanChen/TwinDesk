import Darwin
import IOKit.network

@main
struct USBLinkTests {
    static func main() {
        // All addresses, names and indices here are synthetic fixtures.
        typealias Path = USBLink.NCMPath
        let ready = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST | IFF_MULTICAST)
        let device = Path(driver: "AppleUSBDeviceNCMData", provider: "IOUSBDeviceInterface", hostVendor: nil)
        let host = Path(driver: "AppleUSBNCMData", provider: "IOUSBHostInterface", hostVendor: 0x05ac)
        func pick(_ path: Path?, name: String = "en77", index: UInt32 = 29,
                  flags: UInt32? = nil, ip: UInt32 = 0xa9fe1234) -> USBLink? {
            USBLink.candidate(name: name, index: index, flags: flags ?? ready, ipv4: ip, path: path)
        }
        let baseline = USBLink(name: "en77", index: 29, address: "169.254.18.52")
        precondition(pick(device) == baseline && pick(host) == baseline)
        precondition(pick(host, name: "en15", index: 51)?.index == 51)
        for ip: UInt32 in [0xA9FE0100, 0xA9FEFEFF] {
            precondition(pick(device, ip: ip) != nil)
        }
        for ip: UInt32 in [0, 0x7f000001, 0xc0a80101, 0xa9fd1234, 0xa9fe00ff, 0xa9feff00, 0xa9ff1234] {
            precondition(pick(device, ip: ip) == nil)
        }
        for name in ["", "en", "en1x", "utun2", "bridge0", "awdl0", "lo0", "anpi1"] {
            precondition(pick(device, name: name) == nil)
        }
        precondition(pick(host, index: 0) == nil)
        for flags: UInt32 in [0, UInt32(IFF_UP), UInt32(IFF_RUNNING),
                              ready | UInt32(IFF_LOOPBACK), ready | UInt32(IFF_POINTOPOINT)] {
            precondition(pick(device, flags: flags) == nil)
        }
        precondition(pick(nil) == nil)
        for source in [
            Path(driver: "AppleThunderboltIPPort", provider: "AppleThunderboltIPService", hostVendor: nil),
            Path(driver: "IOSkywalkLegacyEthernet", provider: "IOUserNetworkWLAN", hostVendor: nil),
            Path(driver: "AppleUSBEthernetHostAQM", provider: host.provider, hostVendor: host.hostVendor),
            Path(driver: "AppleUSBDeviceNCMControl", provider: device.provider, hostVendor: nil),
            Path(driver: device.driver, provider: "IOPCIDevice", hostVendor: nil),
            Path(driver: host.driver, provider: host.provider, hostVendor: nil),
            Path(driver: host.driver, provider: host.provider, hostVendor: 0x0bda),
            Path(driver: host.driver, provider: device.provider, hostVendor: nil)
        ] {
            precondition(pick(source) == nil)
        }
        print("PASS: synthetic USB NCM device and host filters")
        let valid = Int(kIONetworkLinkValid), active = Int(kIONetworkLinkActive)
        for required in [false, true] {
            precondition(USBLink.mediaReady(valid | active, requireKnown: required))
            precondition(!USBLink.mediaReady(valid, requireKnown: required))
            precondition(USBLink.mediaReady(nil, requireKnown: required) == !required)
            precondition(USBLink.mediaReady(0, requireKnown: required) == !required)
        }
        print("PASS: stale IPv4 on an inactive USB driver cannot remain a route")

        var scan = USBLink.Scan()
        precondition(scan.hint.contains("数据线"))
        scan.activeNCM = true
        precondition(scan.hint.contains("IPv4"))
        scan.links.append(baseline)
        precondition(scan.hint.contains("重新配对"))
        scan.links.append(pick(host, name: "en15", index: 51)!)
        precondition(scan.hint.contains("多个"))
        precondition(scan.usable == scan.links)
        let other = scan.links[1]
        scan.links.append(pick(device, ip: 0xa9fe1235)!)
        precondition(scan.usable == [other])
        scan.links.remove(at: 1)
        precondition(scan.usable.isEmpty)
        for link in scan.links {
            precondition(!scan.hint.contains(link.address) && !scan.hint.contains(link.name))
        }
        precondition(USBLink.connectionHint().count < 50)
        print("PASS: missing, awaiting IPv4, changed and ambiguous USB hints")

        // Local enumeration only. A disconnected machine legitimately returns [].
        let links = USBLink.available()
        for (offset, link) in links.enumerated() {
            precondition(link.index > 0 && link.name.hasPrefix("en") && link.address.hasPrefix("169.254."))
            precondition(!links.prefix(offset).contains(link))
        }
        print("PASS: local enumeration, candidate count = \(links.count)")
    }
}
