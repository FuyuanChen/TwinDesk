# TwinDesk 商业发行预审

**建议暂缓提交 Mac App Store。** 1.0.0 源码已有本地安装包构建流程，[独立网络测试端](../Tools/check-sandbox.sh)已通过沙盒内双链路回环。[接口测试程序](../Tools/check-interface.sh)也已在本机的一个活动 Apple USB NCM 接口上通过普通和沙盒临时端口绑定。这两项检查均未接管键鼠，尚未证明完整应用能在商店沙盒内控制桌面。开发者尚未加入付费计划，销售主体、名称、价格和地区均待确认。以下为内部清单与文案草稿，未签约、未提交、未发布。

## 先确认商店版能否保留键鼠控制

[Apple 审核指南 2.4.5](https://developer.apple.com/cn/app-store/review/guidelines/#hardware-compatibility) 要求 Mac App Store 应用启用 App Sandbox。[Apple 沙盒说明](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox) 将辅助类应用使用辅助功能 API 列为不兼容行为。[Apple 技术支持的说明](https://developer.apple.com/forums/thread/794253) 也指出沙盒内不支持这类 API。

A 端后台模式依赖 [辅助功能授权和事件过滤](../Sources/DesktopHandoff.swift)，接收端在 [DesktopOutput](../Sources/DesktopOutput.swift) 中用 Quartz 向其他应用发送输入。系统权限开关、普通版运行成功和本机回环测试，都不能证明沙盒允许这两条路径。当前没有 Apple 针对本产品的审核结论。

- [ ] 为商店版建立独立构建配置，启用沙盒并按需申请[网络客户端和服务器权限](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)。核查签名后的实际权限、USB NCM 接口识别、UDP 发现和 TCP 会话。数据线在此提供本地网络连接。
- [ ] 在两台 Mac 上用沙盒构建验证 A 端切到其他应用后仍能触边、快捷键只在目标端生效、B 端能向其他应用发送输入。保留系统版本、拒绝原因和最小复现。若核心路径受阻，向 [Apple 技术支持](https://developer.apple.com/support/technical/) 确认受支持的实现。问题解决前不宣称可上架。
- [ ] 对照[审核指南 2.5.14](https://developer.apple.com/cn/app-store/review/guidelines/#software-requirements)核实双方的明确同意、自动重连提示和控制中指示。确认用户能区分已连接与正在转发输入，并可立即停止。

## 发行准备清单

| 项目 | 完成条件 |
| --- | --- |
| 主体与会员 | 确认个人或组织身份、商店公开署名和品牌权利。按[中国大陆注册流程](https://developer.apple.com/cn/help/account/membership/enrolling-in-the-app/)办理，当前年费 ¥688，以支付页为准。 |
| 商店构建 | 核实正式名称、套装 ID、SKU 和主语言，创建 [macOS App 记录](https://developer.apple.com/cn/help/app-store-connect/create-an-app-record/add-a-new-app)。配置 Apple Distribution 签名及相应描述文件。手工提交安装包时另用 [Mac Installer Distribution](https://developer.apple.com/help/account/certificates/certificates-overview/)。验证旧版权限和钥匙串迁移，预留重新授权、配对的说明。 |
| 收费下载 | 由账户持有人签署[付费 App 协议](https://developer.apple.com/cn/help/app-store-connect/manage-agreements/sign-and-update-agreements)，完成[银行](https://developer.apple.com/cn/help/app-store-connect/manage-banking-information/enter-banking-information)及[税务](https://developer.apple.com/cn/help/app-store-connect/manage-tax-information/provide-tax-information/)资料。确定[买断价格](https://developer.apple.com/cn/help/app-store-connect/manage-app-pricing/set-a-price)和[销售地区](https://developer.apple.com/cn/help/app-store-connect/manage-your-apps-availability/manage-availability-for-your-app-on-the-app-store/)，确认不同 Apple 账户取得安装授权的方式。 |
| 商店资料 | 提供真实支持网址、联系方式、版权主体、[年龄分级](https://developer.apple.com/cn/help/app-store-connect/reference/app-information/app-information/)、公开隐私政策及 App 内入口。按实际使用的 TLS、CryptoKit 和销售地区回答[出口合规问题](https://developer.apple.com/cn/help/app-store-connect/manage-app-information/overview-of-export-compliance)。 |
| 真机验收 | 至少两台 Mac、一根兼容 USB 数据线。宣传三机时另备第三台 Mac 和第二根线。验证左右切换、A 外接屏、睡眠唤醒、重连、撤权、安全输入、按住按键时拔线、单侧断开和紧急退出。覆盖计划支持的系统和硬件，包括 Intel、Apple 芯片及最低系统。记录未测项。[单机测试](TestLab.md)只能覆盖部分场景。 |
| 审核材料 | 准备[实际界面截屏](https://developer.apple.com/cn/help/app-store-connect/reference/app-information/screenshot-specifications/)（例如 2560 × 1600）、复现步骤、所需权限和测试联系人。按[硬件依赖应用的审核要求](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/)用外部相机拍摄真实设备接线、配对及操作，单纯录屏不够。使用专用测试设备和已失效的演示码。 |

**若选择直接分发**，[现有构建](../build.sh)与[打包](../package.sh)默认使用固定自签身份，ZIP 未经 Apple 公证。另建 Developer ID Application 签名流程，开启强化运行时、使用安全时间戳，完成[公证和票据附加](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)后在干净的 Mac 上验证安装与升级。商店提交不另走这套公证流程。直接收费还需另行确认支付、授权和售后安排。

## 商店页面草稿

| 栏位 | 候选内容 |
| --- | --- |
| 名称 | TwinDesk Lab |
| 副标题 | 一套键鼠，跨 Mac 切换 |
| 分类 | 工具 |
| 关键词 | 键盘,鼠标,多屏,跨屏,双机,桌面控制,USB |

将两台 Mac 用兼容的 USB 数据线直连，各自保留自己的应用和桌面。第一次输入六位配对码，在接收端确认。向左或向右移出屏幕，键盘跟着指针切换。反向移回，或按 Esc 回到主控 Mac。

双方选择记住设备后，应用运行时可在重新接线后自动连接。你可以从菜单栏查看连接状态，随时断开。只共享键鼠，不同步剪贴板、文件或屏幕画面。

每台 Mac 均需安装并运行本应用。需要 macOS 13 或更高版本和可建立 USB NCM 网络的直连线。请按系统提示允许本地网络访问。接收端和主控端的后台控制需要辅助功能权限。接收端仅支持主显示器，系统保留快捷键可能留在主控端。

## 隐私说明草稿

配对时，应用通过 USB 本地网络交换发现、验证和屏幕尺寸等必要信息。建立控制会话后，主控端在本地检测指针是否触边。控制切换到另一台 Mac 时，应用通过加密连接将指针位置、点击、滚动、按键和修饰键状态发给目标 Mac。窗口测试模式另传测试区位置和测试符号。按键可能包含敏感内容，请先确认正在操作的电脑。目标应用可能保存你输入的内容。

当前实现未发现向开发者服务器传输输入、保存按键历史、接入广告或分析 SDK 的代码。选择记住设备后，配对凭据保存在本机不同步的[钥匙串项目](../Sources/RememberedPeer.swift)。设备别名、方向和角色等保存在[本机偏好设置](../Sources/DeskFleet.swift)。断开只结束当前连接。可在设备管理中忘记设备，删除本机对应记录。要清除另一台 Mac 上的记录，请在该机也执行忘记操作。可在系统设置中撤销权限。可选的[登录启动](https://developer.apple.com/documentation/servicemanagement/smappservice)通过系统登录项管理，应用不会自动注册。

**公开前需确认**　补充运营者、联系方式、生效日期、支持请求的处理和保留期限。按[审核指南 5.1.1](https://developer.apple.com/cn/app-store/review/guidelines/#privacy)提供公开政策及应用内链接。复核最终构建、第三方组件及服务，符合 [Apple 对数据收集的定义](https://developer.apple.com/cn/app-store/app-privacy-details/)后再决定是否填报“未收集数据”。另按[隐私清单适用平台](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files)复核 `UserDefaults` 和 `systemUptime` 的用途与归档报告。
