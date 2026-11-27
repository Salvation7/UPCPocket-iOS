# UPC Pocket iPhone 真机自测开发计划

目标是让你用自己的 iPhone 和学校账号，可靠地查看课表、使用校园服务。开发环境是 Windows，没有 Mac，还有一台可用作第二测试设备的 iPad。第一个可日用版本要经得起这样的使用场景。连网同步本周课表，第二天在教室没有信号时，仍能查到下一节课的时间和地点。

原有业务以 Android 正式版 **v2.0.9**（`3893e8424cdd9ad04a30682a4f63dc6333b051ee`）为基线。新增校园服务以 **v2.1.0**（`05a1a0e273eb305c45aad8a817259ff41e40d639`）为基线，分阶段接入。引用原项目代码或实质性部分时保留原作者版权和 MIT 许可。[v2.0.9 发布记录](https://github.com/dlam12138/UPCPocket/releases/tag/v2.0.9) · [v2.1.0 发布记录](https://github.com/dlam12138/UPCPocket/releases/tag/v2.1.0) · [上游许可](https://github.com/dlam12138/UPCPocket/blob/05a1a0e273eb305c45aad8a817259ff41e40d639/LICENSE)

## 设备和实现选择

- 用 **Swift + SwiftUI** 重写，交付标准 Xcode 工程。先建一个主 App target 和测试 target，按课表、校园卡等功能放代码。网络请求交给 URLSession，学校交互登录用受限 WKWebView，需跨启动保留的业务凭据放 Keychain。先按实际 iPhone 的 iOS 版本选择部署下限。共享代码从重复出现的业务需求中提取。
- **Windows 编辑 → GitHub Actions 的标准 macOS runner 编译并测试 → Windows AltServer 给真机包签名 → iPhone 安装。** 默认先在本地准备工程。执行云构建时使用你选定的仓库。公开仓库的标准 runner 计算免费，私有仓库先核对账号剩余额度。公开源代码、上传到他人仓库和开通付费服务都需要你自行决定。[GitHub Actions 计费](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
- 自用方案采用免费 Apple 账号和第三方 AltServer。首次用 USB 连接并信任电脑，按设备提示开启开发者模式。Windows 上按住 Shift 点 AltServer 图标即可选择 IPA。免费签名有效期为 7 天，直接安装的包要定期覆盖重签。Apple 账号和两步验证码只在你自己的签名端输入。iPad 后续可用同一构建检验大屏布局。[Apple 个人设备测试规则](https://developer.apple.com/help/account/basics/about-your-developer-account) · [AltServer Windows 准备步骤](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) · [直接安装 IPA 与续签](https://faq.altstore.io/release-notes/altserver)
- 校园功能让 iPhone 直接访问学校或学校指定的服务。个人自测阶段没有 VPS、域名、开发者会员或 TestFlight 的采购需求。校外可达性按功能验证。

## 第 1 步　让一个最小 App 在你的 iPhone 上打开

1. 建可重复构建的 SwiftUI 工程、共享 scheme、稳定的 Bundle ID。首屏只显示应用名、构建号和一项可保存的测试设置。记录目标 iOS、所选 Xcode 和 runner 版本。
2. CI 从干净检出运行模拟器启动测试，再为 `generic/platform=iOS` 编译 arm64 真机版。将设备版 App 按 `Payload/UPCPocket.app` 结构打为待重签 IPA，记录构建号和 SHA-256。CI 使用合成数据，不需要 Apple 或学校账号。
3. 你在 Windows 用 AltServer 安装 A 包，在 iPhone 冷启动并修改测试设置。再用同一 Apple 账号和应用标识覆盖安装更高构建号的 B 包，检查新版构建号和旧设置。随后用相同包验证一次续签操作。在这台设备上分别记录“构建通过”“成功安装”“覆盖后数据保留”。

**交付**为可重复生成的 IPA、CI 测试结果和你在手机上可照做的安装步骤。只看到 CI 绿勾时，真机状态仍为“待测”。安装出错先定位具体环节，包括包的平台、Windows 配对、开发者模式、签名和系统版本。修到能在主屏点开，再依赖这条链路做校园功能。

## 第 2 步　用合成数据做一张真正能用的课表

实现首页今日课程、周课表、切周和课程详情。定义学期、教学周、日期、起止节次与课程实例。校园日历按上海时间、周视图周日开头。把解析、排课和持久化分别测试，让下一步替换成学校数据源时仍复用同一套页面。使用编写的虚构课名和课时，演示数据仅进入测试或预览。

**验收**涵盖跨周日、相邻但不重叠的课程、部分重叠、多节连排、长课名和一整周确实无课。检查小屏、大字体和 VoiceOver 的阅读顺序。每个用例都有已知显示结果，可以在下一版重跑。[正式版课表调整](https://github.com/dlam12138/UPCPocket/releases/tag/v2.0.9)

## 第 3 步　用你自己的账号打通学校登录

从课表这一项业务进入学校官方 HTTPS 登录页，密码、验证码、二次验证均由你在手机上完成。首版只保存必要的课表业务会话，默认不保存学校密码。学校会话如果需要交互，提供回到学校登录页的入口。WKWebView 和 URLSession 的 Cookie 存储要显式衔接，只交接这项服务需要的有效 Cookie。凭据限本机保存。

**验收**从全新安装开始，覆盖登录成功、主动取消、会话过期和重新登录。只有受保护的课表接口返回可解析的业务响应，才确认课表已登录。退出时清理该账号的会话、网页登录数据和私有课表缓存，阻止旧请求在退出或换号后写回。换号竞态先用两个虚构账号自动验，不需要找同学借账号。登录适配以学校允许的登录流程为准。[安卓认证契约](https://github.com/dlam12138/UPCPocket/blob/3893e8424cdd9ad04a30682a4f63dc6333b051ee/API.md) · [上游会话与隐私设计](https://github.com/dlam12138/UPCPocket/blob/3893e8424cdd9ad04a30682a4f63dc6333b051ee/docs/PRIVACY.md)

## 第 4 步　交付可以日用的课表版本

接入 `app.upc.edu.cn` 的课表服务，由 `get-index` 和 `get-datatmp` 的实际响应确定学期与周数据。对齐安卓课程实例、节次和学校页面的显示结果。课表索引没有学号字段，给每次交互登录建立独立的本机会话标识。只在当前会话有效时，按该标识、学期和教学周保存完整结果，并展示最后同步时间。退出后重新登录建立新归属。待办和专注记录属于设备用户，换学校账号后继续保留。[上游账号及课表设计](https://github.com/dlam12138/UPCPocket/blob/3893e8424cdd9ad04a30682a4f63dc6333b051ee/ARCHITECTURE.md#L83-L98)

**真机验收**分四项。① 在校园网同步本周，和学校页面逐项核对当天课程及自己选的一天。② 杀掉 App，开启飞行模式重开，已缓存周能读，未缓存周有明确提示。③ 刷新失败保留上次成功值，登录失效、有效空周、学校返回错误页分别显示。④ 在手机流量下重新请求，记录直连结果。校园专用资源再用学校批准的接入方式复测。学校 WebVPN 网页入口与 iOS 系统 VPN 的可达范围分别记录。完成这一阶段就能开始自己日常使用。[课表实现](https://github.com/dlam12138/UPCPocket/blob/3893e8424cdd9ad04a30682a4f63dc6333b051ee/feature/timetable/src/main/kotlin/com/upcpocket/app/timetable/TimetableService.kt) · [学校 WebVPN 使用说明](https://nic.upc.edu.cn/_s6/2023/0804/c7809a409626/page.psp)

## 第 5 步起　每次交付一项校园功能

| 步骤 | 单次实现范围 | 可以勾选完成的条件 |
| --- | --- | --- |
| 5A | 常用校区、服务页、空闲教室、四个官方网页入口 | 校区偏好重开保留。按校区、教学楼、日期、节次查询，抽查同条件的学校结果。官方链接进系统浏览器。 |
| 5B | 唐岛湾宿舍剩余电量。古镇口学校页面入口 | 区分“剩余 0 度”和失败，缓存带寝室和时间，切换寝室时撤下上一间数据。 |
| 5C | 本人校园卡总余额、过渡余额，再做流水与分页 | 按分计算金额并与校方页面核对。只显示本人。流水离页清空。中途分页失败显示部分结果。 |
| 5D | 石光第二课堂、e 站通，按两次交付 | 先做石光活动检索、学分和个人记录，再做 e 站通事项指南、本人待处理和在办。逐个验证各自的登录、空结果、分页和过期状态。 |
| 6A | 本地待办、截止日期与一次性提醒 | 离线增删改查。拒绝通知仍可保存。编辑、完成或删除任务后原提醒不再误发。 |
| 6B | 番茄钟、历史与统计 | 锁屏、切后台、结束进程再打开，按记录的起止时间恢复。一次完成只记一条历史。 |
| 7A | 三馆座位的只读查询 | 唐岛湾与古镇口东区、求是分别核对认证和数据。列表和座位图一致。时间段、占用与本机隐藏座位可辨。 |
| 7B | 图书馆预约提交 | 用户在确认页选择座位与时段后只提交一次。超时显示结果待核对，重新打开从官方记录核实。开发与自动测试使用合成响应。 |
| 7C | 校园卡充值与微信交接 | 先确认学校支持的 iOS 官方支付入口及回跳要求，再选择学校页面或原生交接。覆盖重复点击、取消、未知结果、回跳和只读查单。只有学校确认本笔订单才显示成功。真实付款只由你主动发起。 |
| 8 | iOS 桌面组件，先今日课表，再补余额、电量、待办 | 先用一个 WidgetKit 扩展在重签后的真机验证 App Groups 共享一条虚构数据。通过后仅共享必要摘要。实测锁屏返回、切日、退出清空和点击打开。显示最近更新时间，刷新频率服从系统调度。 |
| 9 | 日用回归和第二设备适配 | 在自己的 iPhone 连用一个教学周，至少覆盖一次课表跨周和签名刷新。用 iPad 检查大屏、旋转、深色、大字。记录版本、复现步骤和修复后的复测结果。 |

**第 5B、5C 步有独立的网络兼容性问题。** 安卓发布版为余额主机 `jhzf.upc.edu.cn` 和唐岛湾电量主机 `dfcz.upc.edu.cn` 设置了 HTTP 例外。接入前先在自己的设备核实学校是否已有可用的 HTTPS 同等入口。对仍只提供 HTTP 的接口，记录会明文传输的字段，再决定使用校方安全页面、暂缓该查询或接受该主机的最小例外。全 App 保持系统默认的 TLS 校验。余额和电量分别验收。[安卓网络配置](https://github.com/dlam12138/UPCPocket/blob/3893e8424cdd9ad04a30682a4f63dc6333b051ee/app/src/main/res/xml/network_security_config.xml) · [Apple 网络安全说明](https://developer.apple.com/documentation/security/preventing-insecure-network-connections)

**桌面组件的免费真机签名需单独验证。** 可在第 1 步通过后提前做一次最小扩展试验，再决定第 8 步的投入。记录重签后扩展标识、共享容器能否读写，以及主 App 覆盖更新后的行为。即使组件尚待验证，也可以先交付主 App 的课表和其他功能。[Apple 能力表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) · [WidgetKit 刷新机制](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)

## 每一步如何交接

每一项只交付对应功能、必要的回归用例和结果。在本文件末尾写明**完成的步骤、可安装的构建、已经验证的场景、下一步或具体阻塞**。模拟器、合成响应和你在 iPhone 上的真实操作分别标记。真实学号、密码、验证码、Cookie、流水和订单均不进入仓库、CI、测试样本或诊断日志。校园业务回归只在本人设备按需操作。

**切换到 6.2 Sol 后可直接发送下面这段话。**

> 读取工作区的 `IOS_PLAN.md`，从第 1 步开始。先核实本机工具和可用的构建仓库，完成最小 SwiftUI 工程、模拟器启动测试、真机 IPA 构建流程和 Windows 安装步骤。需要我连接 iPhone、输入 Apple 账号或决定远端仓库时再提醒我。等我确认首装和覆盖更新结果后，再进入第 2 步。

## 第 1 步实施记录

- **已完成**。建立 SwiftUI 工程、共享 scheme 和启动测试。主 App 标识为 `org.upcpocket.ios`，最低支持 iOS 17，首台验收设备为 iOS 26。构建流程默认生成构建号 1 和 2，验证设备平台和包信息并生成校验和。
- **已验证**。GitHub Actions 使用 Xcode 26.2 和 iPhone 16 的 iOS 26.2 模拟器。启动、构建号、修改开关、结束 App 后重新打开并读取开关的测试通过，1 项测试、0 失败。[构建与测试记录](https://github.com/Salvation7/UPCPocket-iOS/actions/runs/45036477789)
- **构建状态**。构建 1、2 的待重签 IPA 已下载到本机 `build/ios/iphone-first-test/UPCPocket-unsigned-device-1-1/`。两个包的 SHA-256、arm64 Mach-O 设备平台、`org.upcpocket.ios` 标识和构建号均已重新校验。[GitHub 构建产物](https://github.com/Salvation7/UPCPocket-iOS/actions/runs/45036477789/artifacts/14760725016)
- **真机验收待做**。按 `README.md` 用同一 Apple 账号和 AltServer 签名安装构建 1，打开测试开关，保留原 App 并覆盖安装构建 2。记录能否启动、构建号是否变成 2、开关是否保留及续签结果。收到真机验收结果后再开始第 2 步。

## v2.1.0 校园服务增量

- iOS 首页通过「校园服务」进入学习平台和校园通讯录。学习平台保留五个入口和校外访问帮助，登录由各平台官网负责。可将整组平台固定到首页。通讯录使用发布版的本机公开办公信息，支持按校区筛选、搜索和查看详情。许可随 App 资源保留。[平台地址来源](https://github.com/dlam12138/UPCPocket/blob/05a1a0e273eb305c45aad8a817259ff41e40d639/app/src/main/java/com/upcpocket/app/ui/learning/LearningPlatforms.kt) · [通讯录数据](https://github.com/dlam12138/UPCPocket/blob/05a1a0e273eb305c45aad8a817259ff41e40d639/feature/directory/src/main/assets/campus_directory.json)
- 校园地图先移植地点搜索及地图点位关联，再验证双校区离线路网、步行与骑行切换、定位权限和课表地点跳转。古镇口西区按发布版已有的路网覆盖显示。图书馆刷新变化放到第 7A 步，体育馆和游泳馆入口可随校园生活服务接入。周课表组件和日程待办布局分别放到课表数据及待办功能可用后验收。
- iOS 26.2 模拟器通过三项测试。按公开电话搜索招生办公室并打开详情，学习平台固定后冷启动仍在首页，原有自测开关也继续保存。构建 3 和 4 已下载到本机 `build/ios/campus-services-test/`，已核对 arm64 设备平台、构建号、SHA-256、通讯录和许可证。两包待重签及真机覆盖验收。[本轮构建与测试](https://github.com/Salvation7/UPCPocket-iOS/actions/runs/45121040636)

## v2.1.0 首页和悬浮导航

- 首页和服务页参考 Android v2.1.0。底栏包含首页、课表、服务、专注。iOS 26 使用系统 Liquid Glass，旧版使用模糊材质。构建号和测试开关移到首页右上角设置。[安卓发布版](https://github.com/dlam12138/UPCPocket/releases/tag/v2.1.0)
- iOS 26.2 模拟器通过三项测试，覆盖首页和四个导航入口、通讯录搜索、学习平台固定和自测开关持久化。已核对 `build/ios/android-home-test/` 中构建 5、6 的包标识、构建号、设备架构和 SHA-256。[本轮构建与测试](https://github.com/Salvation7/UPCPocket-iOS/actions/runs/45386446624)
- 用户已打开构建 3。用同一 Apple 账号将构建 5 覆盖到 iPhone 上，检查首页和底栏，打开「覆盖安装测试」。保持 App 已安装，再覆盖构建 6，确认构建号和开关状态。覆盖与续签仍待真机验收。

## 个人课表、校园卡入口、待办和专注

- 课表使用校方交互登录页。成功读取课表索引后，以当前会话获取所选学期和教学周数据。可查看今日课程、周视图和课程详情，离线打开已同步周，退出时清除缓存。用本人账号核对校园网和移动网络下的首次同步、切周和退出结果。
- 本机待办支持截止时间、一次性提醒、修改、完成和删除。专注支持暂停、继续、休息、历史和冷启动恢复。通知送达和锁屏后恢复需在真机验收。
- 校园卡通过学校 HTTPS 页面查看，首页提供入口。安卓读取数字余额的 HTTP 接口没有携带学校登录 Cookie。已查到的 HTTPS 查卡协议还缺少经核实的余额字段和金额单位。本人登录后的页面与金额需真机核对。
- 构建 9 和 10 位于 `build/ios/campus-features-final/`。已核对两包标识、arm64 真机平台和 SHA-256。iPhone 16 / iOS 26.2 模拟器通过 5 项 UI 回归测试，另通过课表合成数据、会话隔离、缓存及计时恢复测试。真机覆盖、校方登录、实际课程和金额仍待验收。[构建与测试](https://github.com/Salvation7/UPCPocket-iOS/actions/runs/45530754385)
