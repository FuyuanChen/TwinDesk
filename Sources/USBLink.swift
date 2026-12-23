import Darwin
import Foundation
import IOKit
import IOKit.network

/// A local address candidate only. IOKit cannot authenticate the peer.
struct USBLink: Hashable {
    let name: String
    let index: UInt32
    let address: String

    static func available() -> [USBLink] { scan(diagnose: false).usable }
    static func connectionHint() -> String { scan(diagnose: true).hint }

    struct Scan {
        var links = [USBLink]()
        var activeNCM = false

        // An alias on one interface must never look like a second computer.
        // If that interface is ambiguous, leave independent cables usable.
        var usable: [USBLink] {
            let groups = Dictionary(grouping: links, by: \.index)
            return links.filter { groups[$0.index]?.count == 1 }
        }

        var hint: String {
            if usable.count > 1 { return "检测到多个 USB 连接，请选择要配对的接口" }
            if links.count > 1 { return "同一 USB 接口有多个本地地址，请检查网络设置" }
            if links.count == 1 { return "USB 网络状态已变化，请重新配对" }
            if activeNCM { return "已识别 USB 连接，链路本地 IPv4 地址尚未就绪，请稍后重试" }
            return "未检测到 Apple USB 网络连接，请用 USB-C 数据线直连两台 Mac"
        }
    }

    private static func scan(diagnose: Bool) -> Scan {
        var result = Scan()
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let head = first else { return result }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let record = cursor?.pointee {
            cursor = record.ifa_next
            guard let addr = record.ifa_addr, let bsd = record.ifa_name else { continue }
            // AF_LINK is present before IPv4 configuration. Only probe extra
            // drivers when reporting an error, never on the session heartbeat.
            if diagnose, !result.activeNCM, addr.pointee.sa_family == AF_LINK {
                let name = String(cString: bsd)
                if name.hasPrefix("en"), registryPath(name, requireActive: true)?.supported == true {
                    result.activeNCM = true
                }
            }
            guard addr.pointee.sa_family == AF_INET,
                  Int(addr.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size else { continue }
            let v4 = UnsafeRawPointer(addr).loadUnaligned(as: sockaddr_in.self).sin_addr
            let name = String(cString: bsd)
            guard let link = candidate(name: name, index: if_nametoindex(bsd),
                                       flags: record.ifa_flags, ipv4: UInt32(bigEndian: v4.s_addr),
                                       path: registryPath(name)),
                  !result.links.contains(link) else { continue }
            result.links.append(link)
        }
        result.links.sort { ($0.index, $0.address) < ($1.index, $1.address) }
        return result
    }

    struct NCMPath {
        let driver: String
        let provider: String
        let hostVendor: Int?

        var supported: Bool {
            switch (driver, provider, hostVendor) {
            case ("AppleUSBDeviceNCMData", "IOUSBDeviceInterface", nil),
                 ("AppleUSBNCMData", "IOUSBHostInterface", 0x05ac): return true
            default: return false
            }
        }
    }

    // AppleUSBDeviceNCMData instances can outlive an unplug. Do not keep
    // a stale IPv4 route when the driver explicitly says the cable is down.
    // Older providers without media status still use the BSD UP/RUNNING flags.
    static func mediaReady(_ status: Int?, requireKnown: Bool) -> Bool {
        guard let status, status & Int(kIONetworkLinkValid) != 0 else { return !requireKnown }
        return status & Int(kIONetworkLinkActive) != 0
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
              path()?.supported == true else { return nil }
        return USBLink(name: name, index: index, address: "169.254.\((ipv4 >> 8) & 255).\(ipv4 & 255)")
    }

    private static func parent(of service: io_registry_entry_t) -> io_registry_entry_t? {
        var entry: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &entry) == KERN_SUCCESS,
              entry != 0 else { return nil }
        return entry
    }

    private static func registryPath(_ name: String, requireActive: Bool = false) -> NCMPath? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, name) else { return nil }
        let interface = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard interface != 0 else { return nil }
        defer { IOObjectRelease(interface) }
        guard IOObjectConformsTo(interface, "IOEthernetInterface") != 0,
              IOObjectConformsTo(interface, "AppleUSBDeviceNCMPrivateEthernetInterface") == 0,
              let driver = parent(of: interface) else { return nil }
        defer { IOObjectRelease(driver) }
        let status = IORegistryEntryCreateCFProperty(driver, kIOLinkStatus as CFString,
                                                    kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        guard mediaReady(status?.intValue, requireKnown: requireActive) else { return nil }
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
