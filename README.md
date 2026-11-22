# UPC Pocket for iPhone

当前版本用于验证个人真机安装和覆盖更新。主屏显示构建号，以及一项保存在本机的「覆盖安装测试」开关。工程支持 iOS 17 及以上。

## 生成真机包

在仓库的 [Actions](https://github.com/Salvation7/UPCPocket-iOS/actions/workflows/ios.yml) 页面运行 **iOS self-test builds**，默认生成构建 1 和 2。工作流先验证模拟器启动和设置保存，再构建两个待重签的 iPhoneOS arm64 IPA。完成后下载名为 `UPCPocket-unsigned-device-…` 的构建产物并解压。里面有两个 IPA、构建清单和 `SHA256SUMS`。

在 macOS 上也能从仓库根目录运行 `bash scripts/build-ios.sh`。使用 Xcode 26.2 和 iPhone 16 的 iOS 26.2 模拟器，或用 `SIMULATOR_DESTINATION` 指定已安装的设备和运行时。

## 在 Windows 安装到自己的 iPhone

1. 依据 AltStore 官方 Windows 指引准备 iTunes、iCloud 和 AltServer。用能传数据的 USB 线连接 iPhone，解锁并点击「信任」。如果手机提示开启开发者模式，前往「设置 → 隐私与安全性 → 开发者模式」，重启后确认。[Windows 指引](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
2. 按住 Shift 点击 Windows 托盘里的 AltServer 图标，选 **Sideload .ipa…**，选择你的 iPhone 和构建 1 的 IPA。Apple 账号及验证信息只在自己的设备上输入。如手机提示开发者不受信任，在「设置 → 通用 → VPN 与设备管理」信任自己的开发者证书。[AltServer 直接安装说明](https://faq.altstore.io/release-notes/altserver)
3. 点击主屏的 **UPC Pocket**，确认显示「构建号 1」。打开「覆盖安装测试」开关，从多任务界面划掉 App 后重新打开，确认开关仍打开。
4. 继续用同一台电脑、同一签名工具和同一 Apple 账号安装构建 2。保留已装的 App，直接覆盖。打开后确认显示「构建号 2」，开关仍打开。
5. 再从 AltServer 安装一次构建 2，确认可以打开且开关仍打开。免费签名有效期为 7 天，日常使用时到期前可以这样重签。当天重装只能验证重签动作，到期时是否还能顺利恢复需真机另测。[Apple 个人设备测试规则](https://developer.apple.com/help/account/basics/about-your-developer-account)

验收时记下构建号、开关状态和任何报错。签名或安装出错时先保留已有 App，便于核对覆盖安装能否保留原数据。
