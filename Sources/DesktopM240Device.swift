import CoreGraphics
import CryptoKit
import Foundation
import IOKit.hid
import IOKit.hidsystem

struct M240Report: Equatable {
    let dx: Int
    let dy: Int
    let buttons: UInt8  // bit 0 left, bit 1 right, bit 2 middle, absolute state
    let wheel: Int
}

// Scope is the single BLE interface validated in PointerLab. The report
// descriptor is pinned before parsing. This is not a generic HID parser.
enum M240Field: Int, CaseIterable {
    case x = 0x10030, y = 0x10031, wheel = 0x10038
    case left = 0x90001, right = 0x90002, middle = 0x90003

    init?(usage: Int, width: Int, relative: Bool) {
        guard let field = Self(rawValue: usage) else { return nil }
        switch field {
        case .x, .y: guard relative && width == 12 else { return nil }
        case .wheel: guard relative && width == 8 else { return nil }
        case .left, .right, .middle: guard !relative && width == 1 else { return nil }
        }
        self = field
    }
}

struct M240Layout {
    private let x, y, left, right, middle, wheel: Int
    let length: Int

    // Read offsets from the actual short items, including constant padding.
    // The element list alone does not say whether the wheel precedes X/Y.
    init?(_ descriptor: Data) {
        var page = 0, size = 0, count = 0, report = 0, bits = 0
        var usages = [Int](), lower: Int?, upper: Int?
        var offsets = [M240Field: Int]()
        var i = descriptor.startIndex
        while i < descriptor.endIndex {
            let prefix = descriptor[i]
            i += 1
            let n = prefix & 3 == 3 ? 4 : Int(prefix & 3)
            guard prefix != 0xfe, descriptor.endIndex - i >= n else { return nil }
            var value = 0
            for j in 0..<n { value |= Int(descriptor[i + j]) << (8 * j) }
            i += n
            let usage = n == 4 ? value : (page << 16) | value
            switch prefix & 0xfc {
            case 0x04: page = value
            case 0x74: size = value
            case 0x84: report = value
            case 0x94: count = value
            case 0xa4, 0xb4: return nil  // Unsupported global push/pop.
            case 0x08: usages.append(usage)
            case 0x18: lower = usage
            case 0x28: upper = usage
            case 0x80 where report == 2:
                guard (1...56).contains(size), (1...56).contains(count),
                      bits + count * size <= 56 else { return nil }
                if value & 1 == 0 {  // Data, not padding.
                    guard value & 2 != 0 else { return nil }  // Variable fields only.
                    if lower != nil || upper != nil {
                        guard let lower, let upper, usages.isEmpty, upper - lower == count - 1 else { return nil }
                        usages = Array(lower...upper)
                    }
                    guard usages.count == count else { return nil }
                    for (j, u) in usages.enumerated() {
                        guard let field = M240Field(usage: u, width: size, relative: value & 4 != 0),
                              offsets[field] == nil else { return nil }
                        offsets[field] = bits + j * size
                    }
                }
                bits += size * count
            case 0x80 where report != 17: return nil
            default: break
            }
            // Every Main item, including a Collection, consumes local items.
            if prefix & 0x0c == 0 {
                usages.removeAll(keepingCapacity: true)
                lower = nil
                upper = nil
            }
        }
        guard let x = offsets[.x], let y = offsets[.y], let wheel = offsets[.wheel],
              let left = offsets[.left], let right = offsets[.right], let middle = offsets[.middle] else { return nil }
        self.x = x
        self.y = y
        self.wheel = wheel
        self.left = left
        self.right = right
        self.middle = middle
        length = 1 + (bits + 7) / 8  // Numbered HID reports include the leading ID.
    }

    func decode(_ bytes: UnsafeBufferPointer<UInt8>) -> M240Report? {
        guard bytes.count == length, bytes[0] == 2 else { return nil }
        var payload = 0
        for i in 1..<length { payload |= Int(bytes[i]) << ((i - 1) * 8) }
        func signed(_ bit: Int, width: Int) -> Int {
            let sign = 1 << (width - 1)
            return (((payload >> bit) & (2 * sign - 1)) ^ sign) - sign
        }
        let buttons = ((payload >> left) & 1) | (((payload >> right) & 1) << 1) |
                      (((payload >> middle) & 1) << 2)
        return M240Report(dx: signed(x, width: 12), dy: signed(y, width: 12),
                          buttons: UInt8(buttons), wheel: signed(wheel, width: 8))
    }
}

enum M240Hardware {
    static var access: String {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return "granted"
        case kIOHIDAccessTypeDenied: return "denied"
        default: return "unknown"
        }
    }

    static func requestAccess() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func matches(_ property: (String) -> Any?) -> Bool {
        func flag(_ key: String) -> Bool? { (property(key) as? NSNumber)?.boolValue }
        guard property(kIOHIDPrimaryUsagePageKey) as? Int == 1,
              property(kIOHIDPrimaryUsageKey) as? Int == 2,
              property(kIOHIDTransportKey) as? String == "Bluetooth Low Energy",
              property(kIOHIDVendorIDKey) as? Int == 0x046d,
              property(kIOHIDProductIDKey) as? Int == 0xb03b,
              property("VendorIDSource") as? Int == 2,
              property(kIOHIDManufacturerKey) as? String == "Logitech",
              property(kIOHIDProductKey) as? String == "LOGI M240 B",
              flag(kIOHIDBuiltInKey) != true, flag("HIDVirtualDevice") == false,
              flag("VirtualHIDDevice") != true, flag("VirtualDevice") != true,
              flag("Privileged") == true, flag("RequiresTCCAuthorization") == true,
              let pairs = property(kIOHIDDeviceUsagePairsKey) as? [[String: Any]],
              pairs.count == 3 else { return false }
        return [(1, 2), (1, 1), (0xff43, 0x0202)].allSatisfy { page, usage in
            pairs.contains { $0[kIOHIDDeviceUsagePageKey] as? Int == page && $0[kIOHIDDeviceUsageKey] as? Int == usage }
        }
    }

    private static func layout(_ service: io_service_t) -> M240Layout? {
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        guard IOObjectConformsTo(service, "IOHIDUserDevice") != 0,
              matches(property), let descriptor = property(kIOHIDReportDescriptorKey) as? Data else { return nil }
        return verifiedLayout(descriptor)
    }

    static func verifiedLayout(_ descriptor: Data) -> M240Layout? {
        guard descriptor.count == 110,
              SHA256.hash(data: descriptor).map({ String(format: "%02x", $0) }).joined() ==
              "790abdbb649ef582e4e77f5a5c4e70aaae1c5f2333645bb8567697c2317d01b7" else { return nil }
        return M240Layout(descriptor)
    }

    // Return all matches for the preferences UI. Opening requires exactly one
    // match with the selected registry ID. Never persist a Bluetooth address.
    static func targets() -> [UInt64] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result = [UInt64]()
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard layout(service) != nil else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, id != 0 else { return [] }
            result.append(id)
        }
        return IOIteratorIsValid(iterator) != 0 ? result : []
    }

    fileprivate static func prepare(_ id: UInt64) -> (IOHIDDevice, M240Layout)? {
        guard id != 0, access == "granted" else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var current: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &current) == KERN_SUCCESS, current == id,
              IOObjectConformsTo(service, "IOHIDDevice") != 0, let layout = layout(service),
              let device = IOHIDDeviceCreate(kCFAllocatorDefault, service),
              IOHIDDeviceConformsTo(device, 1, 2), !IOHIDDeviceConformsTo(device, 1, 6),
              !IOHIDDeviceConformsTo(device, 1, 7),
              let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else { return nil }
        var fields = Set<M240Field>()
        for e in elements where (1...4).contains(IOHIDElementGetType(e).rawValue) {
            let page = Int(IOHIDElementGetUsagePage(e)), usage = Int(IOHIDElementGetUsage(e))
            let report = IOHIDElementGetReportID(e)
            if report == 17, page == 0xff43, !IOHIDElementIsRelative(e),
               [2, 0xffff, Int(UInt32.max)].contains(usage) { continue }
            guard report == 2, page <= 0xffff, usage <= 0xffff, !IOHIDElementIsVirtual(e),
                  let field = M240Field(usage: (page << 16) | usage, width: Int(IOHIDElementGetReportSize(e)),
                                        relative: IOHIDElementIsRelative(e)),
                  fields.insert(field).inserted else { return nil }
        }
        guard fields.count == M240Field.allCases.count else { return nil }
        return (device, layout)
    }
}

// Main-queue context stays alive until IOKit has drained every callback.
// Cancelled contexts cannot deliver input into the next ownership period.
final class M240Callbacks {
    let layout: M240Layout
    static let capacity = 64  // Also accommodates the unused vendor report.
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
    private var report: ((M240Report, Double) -> Void)?
    private var pending = [(M240Report, Double)]()
    private var lost: (() -> Void)?
    private(set) var failed = false

    convenience init(layout: M240Layout, report: @escaping (M240Report) -> Void, lost: @escaping () -> Void) {
        self.init(layout: layout, timed: { frame, _ in report(frame) }, lost: lost)
    }

    init(layout: M240Layout, timed report: @escaping (M240Report, Double) -> Void, lost: @escaping () -> Void) {
        self.layout = layout
        self.report = report
        self.lost = lost
    }

    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    func receive(id: UInt32, bytes: UnsafeBufferPointer<UInt8>, ticks: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        let time = Double(ticks) * Self.secondsPerTick
        // The input timestamp and the sampler use uptime, excluding sleep.
        // Do not assign an old packet the timestamp of a later async delivery.
        // On a driver without a usable clock, keep the existing callback
        // time for direction only. A zero timestamp disables reconstruction.
        let stamp = ticks == 0 || time > now + 0.001 || time < now - 60 ? 0 : min(now, time)
        receive(id: id, bytes: bytes, stamp: stamp)
    }

    func receive(id: UInt32, bytes: UnsafeBufferPointer<UInt8>, stamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard report != nil, id != 17 else { return }
        guard id == 2, let frame = layout.decode(bytes) else { fail(); return }
        // Leave IOKit's callback stack before the owner may close the device.
        guard pending.count < 128 else { fail(); return }
        pending.append((frame, stamp))
        if pending.count == 1 {
            DispatchQueue.main.async { [weak self] in self?.drain() }
        }
    }

    // Called on the same serial queue before either ownership transition.
    // Already decoded frames cannot be stranded behind close()/cancel().
    func drain() {
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        for (frame, stamp) in batch { report?(frame, stamp) }
    }

    func fail() {
        guard !failed, lost != nil else { return }
        failed = true
        report = nil
        DispatchQueue.main.async { [weak self] in self?.lost?() }
    }

    func stop() {
        report = nil
        pending.removeAll()
        lost = nil
    }

    deinit { buffer.deallocate() }
}

enum M240Claim: Equatable {
    case opened, refused, releaseFailed

    static func begin(exclusive: Bool, buttonsUp: () -> Bool,
                      open: () -> IOReturn, close: () -> IOReturn) -> Self {
        // Never take the button-up half of a drag that started on A.
        guard !exclusive || buttonsUp() else { return .refused }
        let result = open()
        if result == kIOReturnSuccess && (!exclusive || buttonsUp()) { return .opened }
        // IOHIDDeviceClass also marks the client open on exclusive-access
        // conflicts. Drop that client rather than waiting for another owner.
        if result == kIOReturnSuccess || result == kIOReturnExclusiveAccess {
            guard close() == kIOReturnSuccess else { return .releaseFailed }
        }
        return .refused
    }
}

// One-shot, main-thread only. Prepare this handle while the shared activity
// listener is running, then close the listener before invoking seize().
final class M240Device {
    private let id: UInt64
    private let device: IOHIDDevice
    private let layout: M240Layout
    private var callbacks: M240Callbacks?
    private var options: IOOptionBits = 0
    private var closed: Bool?

    init?(id: UInt64) {
        guard Thread.isMainThread, let (device, layout) = M240Hardware.prepare(id) else { return nil }
        self.id = id
        self.device = device
        self.layout = layout
    }

    var valid: Bool {
        closed == nil && callbacks?.failed != true && M240Hardware.access == "granted"
    }

    private var buttonsUp: Bool {
        !CGEventSource.buttonState(.hidSystemState, button: .left) &&
        !CGEventSource.buttonState(.hidSystemState, button: .right) &&
        !CGEventSource.buttonState(.hidSystemState, button: .center)
    }

    func seize(onReport: @escaping (M240Report, TimeInterval) -> Void, onLost: @escaping () -> Void) -> Bool {
        open(options: IOOptionBits(kIOHIDOptionsTypeSeizeDevice), report: onReport, lost: onLost)
    }

    func drain() { callbacks?.drain() }

    fileprivate func open(options: IOOptionBits, report: @escaping (M240Report, Double) -> Void, lost: @escaping () -> Void) -> Bool {
        guard Thread.isMainThread, callbacks == nil, valid, M240Hardware.targets() == [id] else { return false }
        let channel = M240Callbacks(layout: layout, timed: report, lost: lost)
        // Install the report buffer before opening so that IOKit can start
        // its input queue immediately when the exclusive claim takes effect.
        IOHIDDeviceSetDispatchQueue(device, .main)
        IOHIDDeviceSetCancelHandler(device) { [device, channel] in
            withExtendedLifetime((device, channel)) {}
        }
        let context = Unmanaged.passUnretained(channel).toOpaque()
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<M240Callbacks>.fromOpaque(context).takeUnretainedValue().fail()
        }, context)
        if options == 0 {
            // Only the shared approach needs a hardware timestamp. Preserve the
            // callback used on the physically validated exclusive path.
            IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, channel.buffer, M240Callbacks.capacity,
                { context, result, _, type, id, bytes, length, ticks in
                    guard let context else { return }
                    let callback = Unmanaged<M240Callbacks>.fromOpaque(context).takeUnretainedValue()
                    guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                          length >= 0, length <= M240Callbacks.capacity else { callback.fail(); return }
                    callback.receive(id: id, bytes: UnsafeBufferPointer(start: bytes, count: length), ticks: ticks)
                }, context)
        } else {
            IOHIDDeviceRegisterInputReportCallback(device, channel.buffer, M240Callbacks.capacity,
                { context, result, _, type, id, bytes, length in
                    // Stamp each exclusive report before async drain can batch several.
                    let arrived = ProcessInfo.processInfo.systemUptime
                    guard let context else { return }
                    let channel = Unmanaged<M240Callbacks>.fromOpaque(context).takeUnretainedValue()
                    guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                          length >= 0, length <= M240Callbacks.capacity else { channel.fail(); return }
                    channel.receive(id: id, bytes: UnsafeBufferPointer(start: bytes, count: length), stamp: arrived)
                }, context)
        }
        let claim = M240Claim.begin(exclusive: options != 0, buttonsUp: { buttonsUp },
                                    open: { IOHIDDeviceOpen(device, options) },
                                    close: { IOHIDDeviceClose(device, options) })
        // Every dispatch-backed device must be activated and cancelled,
        // even if its open failed. The handler retains the buffer until then.
        IOHIDDeviceActivate(device)
        guard claim == .opened else {
            channel.stop()
            IOHIDDeviceCancel(device)
            closed = claim != .releaseFailed
            return false
        }
        self.options = options
        callbacks = channel
        return true
    }

    @discardableResult
    func close() -> Bool {
        precondition(Thread.isMainThread)
        if let closed { return closed }
        guard let callbacks else { closed = true; return true }
        callbacks.stop()
        IOHIDDeviceCancel(device)
        let ok = IOHIDDeviceClose(device, options) == kIOReturnSuccess
        closed = ok
        self.callbacks = nil
        return ok  // A failed close requires the supervised helper to exit.
    }

    deinit { close() }
}

final class M240Activity {
    private let device: M240Device

    init?(id: UInt64, moved: @escaping (M240Report, Double) -> Void, lost: @escaping () -> Void) {
        guard let device = M240Device(id: id),
              device.open(options: 0, report: moved, lost: lost) else { return nil }
        self.device = device
    }

    @discardableResult
    func close() -> Bool { device.drain(); return device.close() }
}
