// CoreHID capability probe. No device enumeration, activation or input reports.
// Start on a vendor-defined usage page only, then optionally try to construct
// an inactive relative mouse. The OS drops both objects when this tool exits.
import CoreHID
import Foundation
import Security

@main
struct VirtualFixture {
    static let key = "com.apple.developer.hid.virtual.device"

    static let vendor = Data([
        0x06, 0x10, 0xff,  // Vendor-defined usage page 0xff10
        0x09, 0x01, 0xa1, 0x01,  // Application collection
        0x09, 0x02, 0x15, 0x00, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x02,  // One unsigned test byte
        0xc0
    ])

    static let mouse = Data([
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01,  // Generic Desktop, Mouse
        0x09, 0x01, 0xa1, 0x00,              // Pointer
        0x09, 0x30, 0x09, 0x31,              // X, Y only
        0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
        0xc0, 0xc0
    ])

    static func create(_ descriptor: Data, productID: UInt32, label: String) -> Bool {
        let properties = HIDVirtualDevice.Properties(
            descriptor: descriptor, vendorID: 0xffff, productID: productID,
            transport: .virtual, product: "TwinDesk Probe \(label)", uniqueID: UUID().uuidString)
        guard let device = HIDVirtualDevice(properties: properties) else {
            print("device=\(label) initializer=nil activated=false reports=0")
            return false
        }
        withExtendedLifetime(device) {
            print("device=\(label) initializer=ok activated=false reports=0")
        }
        return true
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.isEmpty || args == ["--mouse"] else {
            print("Usage: VirtualFixture [--mouse]")
            exit(64)
        }
        guard let task = SecTaskCreateFromSelf(nil) else {
            print("SKIP: unable to check this process's entitlement")
            exit(77)
        }
        let enabled = SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool == true
        print("entitlement=\(key) enabled=\(enabled)")
        guard create(vendor, productID: 0x01, label: "vendor") else {
            print(enabled ? "FAIL: inactive vendor device creation failed" :
                  "SKIP: virtual HID creation unavailable without the entitlement")
            exit(enabled ? 1 : 77)
        }
        if args == ["--mouse"], !create(mouse, productID: 0x02, label: "mouse") {
            print("FAIL: inactive relative mouse creation failed")
            exit(1)
        }
        print("PASS: inactive device construction only. Seizure and cursor behavior remain unverified.")
    }
}
