import AppKit
import Carbon.HIToolbox

/// Lives only between explicit approval and disconnect. The receiving Mac
/// always retains a local disconnect action, even when another app has focus.
final class DesktopControl {
    private let session: Session
    private var capture: DesktopCapture?
    private var output: DesktopOutput?
    private var receiverCursor: DesktopReceiverCursor?
    private var check: Timer?
    private var backgroundEnabled: Bool
    private var activity: NSObjectProtocol?
    private(set) var remote = false
    private(set) var hint = ""
    var changed: () -> Void = {}
    // The owner of multiple sessions arbitrates entry on the main thread.
    // A pending foreground activation also owns the pointer.
    #if LAB_TESTING
    var testEngaged = false
    var testReceiverCursor: DesktopReceiverCursor? {
        didSet {
            guard isLoopbackTest, session.role == .receiver, output != nil else { return }
            receiverCursor?.restore()
            receiverCursor = testReceiverCursor
            if !configuring && !remote { receiverCursor?.connected() }
        }
    }
    private(set) var testReceived = [CGEvent]()
    private var isLoopbackTest: Bool { session.route.link.name == "lo0" }
    #endif
    var engaged: Bool {
        #if LAB_TESTING
        if isLoopbackTest { return testEngaged }
        #endif
        return capture?.engaged ?? remote
    }
    var canEnter: () -> Bool = { true }
    var disconnectAll: (() -> Void)?

    // Editing trust settings must never be possible with forwarded input.
    // Close an active stream before exposing the receiver's controls. An
    // idle stream may stay paired until an actual input arrives.
    var configuring = false {
        didSet {
            if let capture, capture.configuring != configuring { capture.configuring = configuring }
            if session.role == .receiver, configuring {
                receiverCursor?.restore()
                if remote { stopReceiving("本机正在操作菜单或设备管理，已停止接收键鼠。") }
            }
        }
    }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool) {
        self.session = session
        self.backgroundEnabled = backgroundEnabled
        if session.role == .sender {
            capture = DesktopCapture(session: session, side: side, backgroundEnabled: backgroundEnabled)
            capture?.canEnter = { [weak self] in self?.canEnter() == true }
            capture?.emergencyStop = { [weak self] in self?.emergencyStop() }
        }
    }

    func start() {
        #if LAB_TESTING
        // Offscreen pairing tests must not take over real input or install a hot key.
        if isLoopbackTest {
            if session.role == .receiver {
                receiverCursor = testReceiverCursor
                if !configuring { receiverCursor?.connected() }
                output = DesktopOutput { [weak self] event in self?.testReceived.append(event) }
            }
            return
        }
        #endif
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                        reason: "TwinDesk USB desktop session")
        updateStatus(false)
        if let source = capture {
            source.changed = { [weak self] active in self?.updateStatus(active) }
            source.activationFailed = { [weak self] failure in
                self?.hint = failure.message
                self?.changed()
            }
            source.start()
        } else {
            output = DesktopOutput()
            #if !LAB_TESTING
            receiverCursor = .system
            if !configuring { receiverCursor?.connected() }
            #endif
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self else { return }
                if !CGPreflightPostEventAccess() {
                    self.stopReceiving("辅助功能权限已关闭，已结束控制")
                } else if self.remote && IsSecureEventInputEnabled() {
                    self.stopReceiving("B 正在使用安全输入，已结束控制")
                }
            }
            check = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func updateStatus(_ active: Bool) {
        hint = ""
        remote = active
        changed()
    }

    func enter() { capture?.enter() }

    func returnLocal() {
        #if LAB_TESTING
        if isLoopbackTest {
            guard session.role == .sender, testEngaged else { return }
            testEngaged = false
            session.send(.leave)
            updateStatus(false)
            return
        }
        #endif
        capture?.returnLocal()
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        guard backgroundEnabled != enabled else { return }
        backgroundEnabled = enabled
        capture?.setBackgroundEnabled(enabled)
        updateStatus(false)
    }
    func setSide(_ side: DesktopSide) { capture?.setSide(side) }
    func resignFocus() { capture?.resignFocus() }
    func displaysChanged() {
        receiverCursor?.restore()
        capture?.displaysChanged()
    }

    private func stopReceiving(_ message: String) {
        check?.invalidate()
        check = nil
        receiverCursor?.restore()
        receiverCursor = nil
        output?.releaseAll()
        output = nil
        remote = false
        session.stop(message)
    }

    private func validateReceiver() -> Bool {
        #if LAB_TESTING
        if isLoopbackTest { return true } // start() always uses an in-memory sink on this route.
        #endif
        if IsSecureEventInputEnabled() {
            stopReceiving("B 正在使用安全输入，已结束控制")
            return false
        }
        if !remote && !CGPreflightPostEventAccess() {
            stopReceiving("辅助功能权限已关闭，已结束控制")
            return false
        }
        return true
    }

    func receive(_ frame: Frame) {
        guard let output else { return }
        switch frame {
        case .desktop(let input):
            guard !configuring else { return stopReceiving("设备管理期间已停止接收键鼠。") }
            guard validateReceiver() else { return }
            guard receiverCursor?.beforeRemote(input) != false else {
                return stopReceiving("无法恢复接收端指针，已停止接收键鼠。")
            }
            guard output.apply(input) else { return stopReceiving("无法应用键鼠事件，已结束控制") }
            if !remote { updateStatus(true) }
        case .leave:
            output.releaseAll()
            if remote && !configuring { receiverCursor?.left() }
            updateStatus(false)
        default: stopReceiving("意外的桌面控制消息")
        }
    }

    private func emergencyStop() {
        if let disconnectAll { disconnectAll() }
        else { session.disconnect() }
    }

    func stop() {
        capture?.stop()
        capture = nil
        check?.invalidate()
        check = nil
        receiverCursor?.restore()
        receiverCursor = nil
        output?.releaseAll()
        output = nil
        canEnter = { false }
        disconnectAll = nil
        remote = false
        #if LAB_TESTING
        testEngaged = false
        #endif
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    deinit { stop() }
}
