import Darwin
import Foundation
import IOKit

/// A local address candidate only. IOKit cannot authenticate the peer.
struct USBLink: Equatable {
    let name: String
    let index: UInt32
    let address: String

    static func available() -> [USBLink] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let head = first else { return [] }
        defer { freeifaddrs(head) }

        var links = [USBLink]()
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let record = cursor?.pointee {
            cursor = record.ifa_next
            guard let addr = record.ifa_addr, let bsd = record.ifa_name,
                  addr.pointee.sa_family == AF_INET,
                  Int(addr.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size else { continue }
            let v4 = UnsafeRawPointer(addr).loadUnaligned(as: sockaddr_in.self).sin_addr
            let name = String(cString: bsd)
            guard let link = candidate(name: name, index: if_nametoindex(bsd),
                                       flags: record.ifa_flags, ipv4: UInt32(bigEndian: v4.s_addr),
                                       path: registryPath(name)),
                  !links.contains(link) else { continue }
            links.append(link)
        }
        return links.sorted { ($0.index, $0.address) < ($1.index, $1.address) }
    }

    struct NCMPath {
        let driver: String
        let provider: String
        let hostVendor: Int?
    }

    // Pure selection logic for fixtures. IPv4 is a host-order integer.
    static func candidate(name: String, index: UInt32, flags: UInt32, ipv4: UInt32,
                          path: @autoclosure () -> NCMPath?) -> USBLink? {
        let required = UInt32(IFF_UP | IFF_RUNNING)
        guard index > 0, name.hasPrefix("en"), name.utf8.count > 2,
              name.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }),
              flags & required == required, flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
              // RFC 3927 reserves the first and last /24 of 169.254/16.
              (0xA9FE0100...0xA9FEFEFF).contains(ipv4),
              let source = path() else { return nil }
        switch (source.driver, source.provider, source.hostVendor) {
        case ("AppleUSBDeviceNCMData", "IOUSBDeviceInterface", nil),
             ("AppleUSBNCMData", "IOUSBHostInterface", 0x05ac):
            return USBLink(name: name, index: index, address: "169.254.\((ipv4 >> 8) & 255).\(ipv4 & 255)")
        default:
            return nil
        }
    }

    private static func parent(of service: io_registry_entry_t) -> io_registry_entry_t? {
        var entry: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &entry) == KERN_SUCCESS,
              entry != 0 else { return nil }
        return entry
    }

    private static func registryPath(_ name: String) -> NCMPath? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, name) else { return nil }
        let interface = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard interface != 0 else { return nil }
        defer { IOObjectRelease(interface) }
        guard IOObjectConformsTo(interface, "IOEthernetInterface") != 0,
              IOObjectConformsTo(interface, "AppleUSBDeviceNCMPrivateEthernetInterface") == 0,
              let driver = parent(of: interface) else { return nil }
        defer { IOObjectRelease(driver) }
        guard let driverClass = IOObjectCopyClass(driver)?.takeRetainedValue() as String?,
              let provider = parent(of: driver) else { return nil }
        defer { IOObjectRelease(provider) }
        if IOObjectConformsTo(provider, "IOUSBDeviceInterface") != 0 {
            return NCMPath(driver: driverClass, provider: "IOUSBDeviceInterface", hostVendor: nil)
        }
        // The generic host NCM driver also handles third-party USB NICs.
        guard IOObjectConformsTo(provider, "IOUSBHostInterface") != 0,
              let device = parent(of: provider) else { return nil }
        defer { IOObjectRelease(device) }
        guard IOObjectConformsTo(device, "IOUSBHostDevice") != 0,
              let vendor = IORegistryEntryCreateCFProperty(device, "idVendor" as CFString,
                                                           kCFAllocatorDefault, 0)?
                            .takeRetainedValue() as? NSNumber else { return nil }
        return NCMPath(driver: driverClass, provider: "IOUSBHostInterface", hostVendor: vendor.intValue)
    }
}
