import Foundation
import CryptoKit
import IOKit.hid
import IOKit.hidsystem

enum Registry {
    static var listenAccess: String {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return "granted"
        case kIOHIDAccessTypeDenied: return "denied"
        default: return "unknown"
        }
    }

    static func devices() throws -> [Candidate] {
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator)
        guard status == KERN_SUCCESS else { throw Failure("registry service unavailable " + hex(status)) }
        defer { IOObjectRelease(iterator) }
        var result: [Candidate] = []
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            if let item = describe(entry) { result.append(item) }
        }
        return result.sorted { $0.id < $1.id }
    }

    // Only static interface metadata, including a model name and the layout
    // descriptor. Never read actual reports, device addresses or serials.
    static func describe(_ service: io_service_t) -> Candidate? {
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let mouse = (property(kIOHIDPrimaryUsagePageKey) as? Int) == 1 &&
                    (property(kIOHIDPrimaryUsageKey) as? Int) == 2
        let raw = property(kIOHIDDeviceUsagePairsKey) as? [[String: Any]] ?? []
        let pairs = raw.map { ($0[kIOHIDDeviceUsagePageKey] as? Int ?? -1,
                               $0[kIOHIDDeviceUsageKey] as? Int ?? -1) }
        guard mouse || pairs.contains(where: { $0 == (1, 2) }) else { return nil }
        var number: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &number) == KERN_SUCCESS else { return nil }
        let bus = property(kIOHIDTransportKey) as? String ?? "unknown"
        let userDevice = IOObjectConformsTo(service, "IOHIDUserDevice") != 0
        let virtualFlag = (property("HIDVirtualDevice") as? NSNumber)?.boolValue
        let virtual = virtualFlag == true || (property("VirtualHIDDevice") as? NSNumber)?.boolValue == true ||
                      (property("VirtualDevice") as? NSNumber)?.boolValue == true
        var identity: M240Identity?
        if mouse, userDevice, !virtual, bus == "Bluetooth Low Energy",
           let vendor = property(kIOHIDVendorIDKey) as? Int, vendor == 0x046d,
           let model = property(kIOHIDProductIDKey) as? Int, model == 0xb03b,
           let data = property(kIOHIDReportDescriptorKey) as? Data, data.count == 110 {
            identity = M240Identity(
                manufacturer: property(kIOHIDManufacturerKey) as? String ?? "",
                product: property(kIOHIDProductKey) as? String ?? "",
                vendor: vendor, model: model, vendorSource: property("VendorIDSource") as? Int ?? -1,
                virtualFlag: virtualFlag, privileged: (property("Privileged") as? NSNumber)?.boolValue == true,
                requiresTCC: (property("RequiresTCCAuthorization") as? NSNumber)?.boolValue == true,
                descriptorSHA256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        return Candidate(id: number, bus: bus, builtIn: (property(kIOHIDBuiltInKey) as? NSNumber)?.boolValue == true,
                         isVirtual: virtual, primaryMouse: mouse, pairs: pairs, userDevice: userDevice, identity: identity)
    }

    static func requireSingleTarget(_ id: UInt64) throws {
        let targets = try devices().filter { $0.isM240 }
        guard targets.count == 1, targets.first?.id == id else {
            throw Failure("expected exactly one matching LOGI M240 B with the selected current ID")
        }
    }

    static func describeElement(_ element: IOHIDElement) -> MouseElement {
        let t = IOHIDElementGetType(element).rawValue
        return MouseElement(page: Int(IOHIDElementGetUsagePage(element)), usage: Int(IOHIDElementGetUsage(element)),
                            relative: IOHIDElementIsRelative(element), input: (1...4).contains(t),
                            reportID: Int(IOHIDElementGetReportID(element)), bits: Int(IOHIDElementGetReportSize(element)))
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ detail: String) { description = detail }
}

func hex(_ status: IOReturn) -> String { String(format: "0x%08x", UInt32(bitPattern: status)) }

final class ExclusiveMouse {
    private let device: IOHIDDevice
    private let registryID: UInt64
    private let flags = IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
    private var claimed = false
    private weak var trial: Trial?
    private(set) var openCode: IOReturn?
    private(set) var closeCode: IOReturn?

    init(id: UInt64) throws {
        guard id != 0 else { throw Failure("invalid ID") }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != 0 else { throw Failure("id not present") }
        defer { IOObjectRelease(service) }
        guard IOObjectConformsTo(service, "IOHIDDevice") != 0,
              let candidate = Registry.describe(service), candidate.id == id else { throw Failure("not a mouse") }
        guard candidate.isM240 else { throw Failure("refused: " + (candidate.rejection ?? "not M240 B")) }
        try Registry.requireSingleTarget(id)
        guard Registry.listenAccess == "granted" else {
            throw Failure("input monitoring unavailable; no permission requested")
        }
        guard let mouse = IOHIDDeviceCreate(kCFAllocatorDefault, service),
              IOHIDDeviceConformsTo(mouse, 1, 2), !IOHIDDeviceConformsTo(mouse, 1, 6),
              !IOHIDDeviceConformsTo(mouse, 1, 7),
              let list = IOHIDDeviceCopyMatchingElements(mouse, nil, 0) as? [IOHIDElement],
              !list.contains(where: { Registry.describeElement($0).axis != nil && IOHIDElementIsVirtual($0) }),
              MouseElement.m240Eligible(list.map(Registry.describeElement)) else {
            throw Failure("the M240 B relative X/Y element check failed")
        }
        registryID = id
        device = mouse
    }

    func revalidate() throws {
        try Registry.requireSingleTarget(registryID)
        guard Registry.listenAccess == "granted" else { throw Failure("input monitoring no longer granted") }
    }

    func open(for trial: Trial) -> Bool {
        precondition(Thread.isMainThread)
        guard !claimed, openCode == nil, Registry.listenAccess == "granted" else { return false }
        let rc = IOHIDDeviceOpen(device, flags)
        openCode = rc
        guard rc == kIOReturnSuccess else { return false }
        claimed = true
        self.trial = trial
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let filters = [0x30, 0x31].map {
            [kIOHIDElementUsagePageKey as String: 1, kIOHIDElementUsageKey as String: $0,
             kIOHIDElementReportIDKey as String: 2]
        }
        IOHIDDeviceSetInputValueMatchingMultiple(device, filters as CFArray)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<ExclusiveMouse>.fromOpaque(context).takeUnretainedValue().trial?.stop(.unplugged)
        }, ctx)
        IOHIDDeviceRegisterInputValueCallback(device, { context, result, _, value in
            guard let context else { return }
            let driver = Unmanaged<ExclusiveMouse>.fromOpaque(context).takeUnretainedValue()
            guard let session = driver.trial else { return }
            guard result == kIOReturnSuccess else { session.stop(.inputError); return }
            guard IOHIDValueGetLength(value) <= MemoryLayout<Int>.size,
                  let axis = Registry.describeElement(IOHIDValueGetElement(value)).m240Axis else { return }
            session.receive(axis, by: IOHIDValueGetIntegerValue(value), now: ProcessInfo.processInfo.systemUptime)
        }, ctx)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        return true
    }

    @discardableResult
    func close() -> Bool {
        guard claimed else { return closeCode == kIOReturnSuccess }
        claimed = false
        trial = nil
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceRegisterRemovalCallback(device, nil, nil)
        let rc = IOHIDDeviceClose(device, flags)
        closeCode = rc
        return rc == kIOReturnSuccess
    }

    deinit { if claimed { close() } }
}
