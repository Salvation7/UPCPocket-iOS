# UPC Pocket for iPhone

首页和四栏导航以 Android v2.1.0 为参考。iOS 26 及以上使用系统 Liquid Glass 底栏，其余受支持版本使用系统模糊材质。最低支持 iOS 17。构建号和保存在本机的「覆盖安装测试」开关位于首页右上角的「设置」。

- 在「课表」登录学校账号后可同步教学周。在有缓存时可离线查看这一周，首页按上海时间显示今日课程。退出课表账号会清除该会话的本机课表。
- 从首页「待办」添加、编辑或完成任务，截止时间和一次性提醒可以分别设置。「专注」提供计时、暂停、休息和历史记录，重新打开 App 可恢复计时。
- 首页显示最近一次经本人校园卡账户读取的余额。地图和通讯录可离线使用。逐项功能、学校交接步骤和真机验收见[安卓移植对照](ANDROID_PARITY.md)。

## 生成真机包

在私有仓库的 [Actions](https://github.com/Salvation7/UPCPocket-iOS/actions/workflows/ios.yml) 中运行 **iOS self-test builds**，填写本次构建号。常规更新生成一个 iPhoneOS arm64 IPA，宿主和 WidgetKit 扩展都带有本地重签所需的权限声明。下载 `UPCPocket-device-…` 产物并解压，可得到 IPA、构建清单和 SHA-256。首次专门验证覆盖安装时，才需要填写第二个构建号。

在 macOS 上也能从仓库根目录运行 `bash scripts/build-ios.sh`。使用 Xcode 26.2 和 iPhone 16 的 iOS 26.2 模拟器，或用 `SIMULATOR_DESTINATION` 指定已安装的设备和运行时。

## 在 Windows 安装到自己的 iPhone

1. 按 AltStore 官方指引准备 Apple 官网版 iTunes、iCloud 和 AltServer。用能传数据的 USB 线连接 iPhone，解锁并点击「信任」。如果手机提示开启开发者模式，前往「设置 → 隐私与安全性 → 开发者模式」，重启后确认。[AltServer 的 Windows 依赖](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
2. 按住 Shift 点击 Windows 托盘里的 AltServer 图标，选 **Sideload .ipa…**，选择你的 iPhone 和本次构建的 IPA。Apple 账号及验证信息只在自己的设备上输入。如手机提示开发者不受信任，在「设置 → 通用 → VPN 与设备管理」信任自己的开发者证书。[AltServer 直接安装说明](https://faq.altstore.io/release-notes/altserver)
3. 打开 **UPC Pocket**，点首页右上角齿轮。在「设置 → 自测」确认构建号，然后打开「覆盖安装测试」开关。从多任务界面划掉 App 后重新打开，在同一页确认开关仍打开。
4. 测试两次独立构建之间的覆盖更新时，继续用同一台电脑、同一签名工具和同一 Apple 账号，保留已装的 App 并覆盖安装较高构建号的 IPA。打开后在「设置 → 自测」确认构建号已更新、开关仍打开。
5. 再从 AltServer 安装一次较高构建号的 IPA，确认可以打开且开关仍打开。免费签名有效期为 7 天，日常使用时到期前可以这样重签。当天重装只能验证重签动作，到期时是否还能顺利恢复需真机另测。[Apple 个人设备测试规则](https://developer.apple.com/help/account/basics/about-your-developer-account)

用 USB 可以完成上述验收。安装了 Windows 版 Apple Music 或 Apple TV 时，通过「Apple 设备」管理和同步 iPhone。需要设置无线同步时，先插线，在「Apple 设备」的边栏选中 iPhone，再进入「常规」，勾选「接入 Wi-Fi 时显示此 iPhone」并点击「应用」。[Apple 的 Windows 设备同步说明](https://support.apple.com/zh-cn/guide/devices-windows/mchl388b22c3/windows) · [AltStore 的有线安装说明](https://faq.altstore.io/altstore-classic/troubleshooting-guide)

验收时记下构建号、开关状态和任何报错。签名或安装出错时先保留已有 App，便于核对覆盖安装能否保留原数据。
