# 外接鼠标独占的可行性与风险

资料核对日期为 2026 年 12 月 23 日。A 接外接鼠标，B 接收位移。本文给出技术依据和验收建议，具体运行结果以原型测试报告为准。

**建议仅在 A 端验证单个外接鼠标。** 独占成功有望阻止该设备继续驱动 A 的指针。A 上静止的箭头能否消失、应用焦点能否保持、退出后鼠标能否立即恢复，必须分别验证。任一项缺少证据，都不能宣称彻底解决双光标。

## 可核实的边界

| 事项 | 资料能证明什么 | 对原型的影响 |
| --- | --- | --- |
| 独占范围 | Apple 的 [IOHIDDeviceOpen](https://developer.apple.com/documentation/iokit/1588670-iohiddeviceopen) 支持[独占选项](https://developer.apple.com/documentation/iokit/1556660-anonymous/kiohidoptionstypeseizedevice)。成功后系统与其他客户端不再收到该设备的事件。 | 只选一个明确的鼠标接口。独占后须直接读取它的相对位移，不能指望原系统鼠标事件仍会送达。其他鼠标和触控板仍可能移动 A 的指针。 |
| 复合设备 | [DeviceUsagePairs](https://developer.apple.com/documentation/iokit/kiohiddeviceusagepairskey) 描述多个顶层用途。Apple [公开实现](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDFamily/IOHIDLibUserClient.cpp#L656-L679) 对键盘独占有额外权限检查。 | 排除内置、键鼠混合、用途不明和无法唯一识别的设备。无线接收器可能暴露多个接口。不要仅凭名称、厂商或主用途决定能否独占。公开源码只代表对应实现，不能推导所有鼠标都需管理员权限或普通用户一定能打开。 |
| 输入权限 | Apple [输入监控说明](https://support.apple.com/zh-hans/guide/mac-help/mchl4cedafb6/mac) 及 [DTS 答复](https://developer.apple.com/forums/thread/804793) 提到系统识别的鼠标也涉及输入监控。 | 分开记录能否枚举、独占打开的返回码、真实位移报告是否到达。辅助功能开关、同名软件已有权限、设备出现在列表里，均不能代替这三项。 |
| 光标与焦点 | [CGDisplayHideCursor](https://developer.apple.com/documentation/coregraphics/cgdisplayhidecursor%28_%3A%29) 通常要求前台，[鼠标与光标分离](https://developer.apple.com/documentation/coregraphics/cgassociatemouseandmousecursorposition%28_%3A%29) 也面向前台。[临时隐藏](https://developer.apple.com/documentation/appkit/nscursor/sethiddenuntilmousemoves%28_%3A%29) 在鼠标移动时解除。 | 独占不负责隐藏箭头。不要通过激活原型来制造成功结果。分别记录焦点切换、系统位置与外部拍摄结果，避免把隐藏接口成功视为肉眼不可见。 |
| 退出恢复 | [IOHIDDeviceClose](https://developer.apple.com/documentation/iokit/1588668-iohiddeviceclose) 关闭连接。Apple [公开实现的 stop 路径](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDFamily/IOHIDLibUserClient.cpp#L492-L507) 会调用 close。 | 文档没有给出强退后的恢复时限。进程挂起仍可能持有设备，进程内定时器也可能停摆。应有独立期限保护，并实测强退后物理输入是否恢复。 |

## 商业化约束

Mac App Store [要求启用 App Sandbox](https://developer.apple.com/documentation/security/app-sandbox)。[USB](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.usb) 和[蓝牙](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.bluetooth) 权利描述对应设备访问能力，没有承诺能独占特定鼠标。沙盒版和普通版应分开验证，记录各自签名身份、沙盒权利、输入监控状态和独占结果。虚拟设备的创建和真实鼠标的打开是两条不同路径，任一条失败均不能直接判定另一条失败。

Apple 将辅助类应用使用辅助功能 API 列入[沙盒不兼容功能](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox)，[DTS 也说明了限制](https://developer.apple.com/forums/thread/794253)。即使独占鼠标通过，完整产品的 A 端快捷键拦截和 B 端跨应用输入仍需单独验证。嵌入命令行工具需继承沙盒。商店可行性目前未确认。

## 真机验证顺序

1. **先验收可恢复性。** 在专用测试 Mac 上保留独立触控板和键盘。只对明确选择的外接鼠标做短时独占。分别测正常结束、超时、持有进程挂起与被强停、拔插、睡眠唤醒。记录从退出到该鼠标再次驱动本机的时间。若鼠标无法恢复，暂停扩大测试。
2. **再验收单光标。** 同一前台编辑器选中文字，使用同一外接鼠标先测普通模式，再测独占。B 可先用内存接收端。向两侧连续移动并折返，核对 B 有位移、A 无跟随与悬停、原应用始终在前台、选区颜色保持、A 不留静止箭头。在空白测试桌面外部拍摄 A，最终用两台实体机同框核对。[Deskflow 的同类报告](https://github.com/deskflow/deskflow/pull/10231) 曾出现录屏和实体屏幕不一致，只作为选择观测方式的依据。
3. **最后扩展覆盖。** 先测有线 USB 相对鼠标，再测蓝牙、无线接收器和高回报率鼠标。比较快速折返、首个与最后一个位移、速度曲线、滚轮方向及按键释放。原始 HID 计数与系统加速后的屏幕位移可能不同，需用相同物理行程对照。复合接收器和触控板先作为拒绝用例，不能自动扩大到其他设备。

建议覆盖 macOS 13、14、15、26 和计划支持的更新版本，按实际可用组合抽测 Intel 与 Apple 芯片。面向 13、14 保留 IOKit 路径。[Core HID 的 HIDDeviceClient](https://developer.apple.com/documentation/corehid/hiddeviceclient) 从 macOS 15 起提供，其 [seizeDevice](https://developer.apple.com/documentation/corehid/hiddeviceclient/seizedevice%28%29) 持有到客户端销毁，不能套用 IOKit 的关闭语义。跨系统编译成功只证明能构建。

## 跨平台迁移

- **Windows** 可以复用位移、按钮与会话状态模型。发送端需另验本机输入抑制。[Raw Input](https://learn.microsoft.com/en-us/windows/win32/inputdev/about-raw-input) 支持后台读取，[RIDEV_NOLEGACY](https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-rawinputdevice) 的限制针对注册应用。接收端 [SendInput](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput) 有完整性级别限制。
- **iPadOS** 的[沙盒](https://support.apple.com/zh-cn/guide/security/sec15bfe098e/web)要求经系统开放服务跨应用操作。未核实到普通第三方应用可向任意其他应用全局注入键鼠的公开接口。苹果的[通用控制](https://support.apple.com/zh-cn/102459)是系统能力，不能据此承诺兼容。
