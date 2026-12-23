// Linked instead of DesktopM240Device. No IOKit, TCC or cursor calls.
import Foundation

struct M240Report: Equatable {
    let dx, dy: Int
    let buttons: UInt8
    let wheel: Int
}

enum M240Hardware {
    static var access = "granted"
    static var ids: [UInt64] = [7]
    static func targets() -> [UInt64] { ids }
    static var fixture: String { ProcessInfo.processInfo.environment["M240_FIXTURE"] ?? "motion" }
}

final class M240Activity {
    init?(id: UInt64, moved: @escaping (Int, Int) -> Void, lost: @escaping () -> Void) {
        guard id == 7 else { return nil }
        let sign = M240Hardware.fixture == "left" ? -1 : 1
        if M240Hardware.fixture == "late" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.006) { moved(sign, 1) }
        } else { moved(sign, 1) }
    }
    @discardableResult func close() -> Bool { true }
}

final class M240Device {
    private(set) var valid = true
    init?(id: UInt64) { if id != 7 { return nil } }

    func seize(onReport: @escaping (M240Report) -> Void, onLost: @escaping () -> Void) -> Bool {
        let mode = M240Hardware.fixture
        if mode == "refuse" { return false }
        if mode == "stuckOpen" { signal(SIGTERM, SIG_IGN); raise(SIGSTOP) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.006) { [weak self] in
            guard self?.valid == true else { return }
            switch mode {
            case "unplug": onLost()
            case "crash": exit(71)
            case "hang": signal(SIGTERM, SIG_IGN); raise(SIGSTOP)
            case "idle", "drift", "trackpad", "settings", "escape": break
            case "left", "right", "tail":
                let sign = mode == "left" ? 1 : -1
                onReport(M240Report(dx: 18 * sign, dy: 0, buttons: 0, wheel: 0))
                onReport(M240Report(dx: 10 * sign, dy: 20, buttons: 0, wheel: 0))
                if mode == "tail" {
                    onReport(M240Report(dx: -3, dy: 1, buttons: 0, wheel: 0))
                    onReport(M240Report(dx: -4, dy: 2, buttons: 0, wheel: 0))
                }
            default:
                onReport(M240Report(dx: -2048, dy: 2047, buttons: 7, wheel: -128))
                onReport(M240Report(dx: 0, dy: 0, buttons: 0, wheel: 127))
            }
        }
        return true
    }
    @discardableResult func close() -> Bool {
        if M240Hardware.fixture == "tail" { Thread.sleep(forTimeInterval: 0.008) }
        valid = false
        return M240Hardware.fixture != "closeError"
    }
}
