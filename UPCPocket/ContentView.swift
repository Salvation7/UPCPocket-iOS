import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("services.learning-platforms.pinned") private var learningPlatformsPinned = false
    @AppStorage("appearance.palette") private var palette = "蓝"
    @AppStorage("appearance.mode") private var mode = "跟随系统"
    @State private var tab: PocketTab = .home
    @State private var paths: [PocketTab: [PocketRoute]] = [:]
    @State private var timetableGrid = false
    @StateObject private var timetable = SchoolTimetableStore()
    @StateObject private var tasks = PocketTaskStore()
    @StateObject private var focus = PocketFocusStore()

    var body: some View {
        tabs
            .tint(CampusColors.palette(palette))
            .preferredColorScheme(mode == "深色" ? .dark : mode == "浅色" ? .light : nil)
            .onReceive(timetable.$cache) { PocketWidgetBridge.publishTimetable($0) }
            .onOpenURL(perform: openWidget)
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $tab) {
                ForEach(PocketTab.allCases) { item in
                    Tab(item.title, systemImage: item.symbol, value: item) { tabStack(item) }
                        .accessibilityIdentifier(item.accessibilityID)
                }
            }
        } else {
            TabView(selection: $tab) {
                ForEach(PocketTab.allCases) { item in
                    tabStack(item)
                        .tabItem { Label(item.title, systemImage: item.symbol) }
                        .tag(item)
                }
            }
        }
    }

    private func tabStack(_ item: PocketTab) -> some View {
        NavigationStack(path: Binding(
            get: { paths[item, default: []] },
            set: { paths[item] = $0 }
        )) {
            tabPage(item)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CampusColors.page.ignoresSafeArea())
                .navigationDestination(for: PocketRoute.self, destination: destination)
        }
    }

    @ViewBuilder private func tabPage(_ item: PocketTab) -> some View {
        switch item {
        case .home:
            CampusDashboard(learningPlatformsPinned: learningPlatformsPinned, timetable: timetable, tasks: tasks) { tab = $0 }
        case .timetable:
            SchoolTimetableView(store: timetable, grid: $timetableGrid).environmentObject(tasks)
        case .services:
            CampusServicesView(learningPlatformsPinned: $learningPlatformsPinned)
        case .focus:
            PocketFocusView(store: focus).environmentObject(tasks)
        }
    }

    @ViewBuilder private func destination(_ route: PocketRoute) -> some View {
        switch route {
        case .settings: PocketSettings(timetable: timetable)
        case .schoolAccount: SchoolAccountSettings(timetable: timetable)
        case .tasks: PocketTasksView(store: tasks)
        case .service(let service): service.destination(learningPlatformsPinned: $learningPlatformsPinned)
        }
    }

    private func openWidget(_ url: URL) {
        guard let kind = PocketWidgetKind(url: url) else { return }
        switch kind {
        case .today: openHome()
        case .week:
            timetable.selectCurrentWeek()
            timetableGrid = true
            paths[.timetable] = []
            tab = .timetable
        case .tasks: openHome(.tasks)
        case .power: openHome(.service(.electricity))
        case .balance: openHome(.service(.campusCardBalance))
        }
    }

    private func openHome(_ route: PocketRoute? = nil) {
        paths[.home] = route.map { [$0] } ?? []
        tab = .home
    }
}

enum PocketRoute: Hashable {
    case settings, schoolAccount, tasks, service(CampusService)
}

private enum PocketTab: String, CaseIterable, Identifiable {
    case home, timetable, services, focus

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "首页"
        case .timetable: "课表"
        case .services: "服务"
        case .focus: "专注"
        }
    }

    var accessibilityID: String {
        self == .services ? "campus-services" : "\(rawValue)-tab"
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .timetable: "calendar"
        case .services: "square.grid.2x2"
        case .focus: "timer"
        }
    }
}

private struct CampusDashboard: View {
    @AppStorage("home.webPins") private var webPins = ""
    @AppStorage("home.pinnedServices") private var pinned = CampusService.initialPins
    @ObservedObject private var card = SchoolCardStore.shared
    let learningPlatformsPinned: Bool
    @ObservedObject var timetable: SchoolTimetableStore
    @ObservedObject var tasks: PocketTaskStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let selectTab: (PocketTab) -> Void

    var body: some View {
        CampusPage {
            TimelineView(.everyMinute) { context in
                Text(verbatim: Self.campusDate.string(from: context.date))
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("今日课程")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("today-courses")
                TimetableTodaySummary(store: timetable)
                if !timetable.authenticated {
                    NavigationLink(value: PocketRoute.schoolAccount) {
                        Label("学校账号", systemImage: "person.crop.circle")
                    }
                    .accessibilityIdentifier("home-school-account")
                }
                Button("查看课表", systemImage: "calendar") { selectTab(.timetable) }
                    .campusActionStyle()
                    .controlSize(.large)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .campusCard()

            PocketTaskSummary(store: tasks)
            shortcuts
            campusCard
        }
        .navigationTitle("UPC Pocket")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("UPC Pocket").font(.headline).accessibilityIdentifier("home-brand")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: PocketRoute.settings) {
                    Label("设置", systemImage: "gearshape")
                }
                .accessibilityIdentifier("home-settings")
            }
        }
    }

    private var shortcuts: some View {
        let columnCount = typeSize.isAccessibilitySize ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: columnCount)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("常用服务")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CampusColors.muted)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("home-shortcuts")
                Spacer()
                Button("全部服务") { selectTab(.services) }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CampusColors.accent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("all-campus-services")
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(homeServices) { service in
                    NavigationLink(value: PocketRoute.service(service)) {
                        HStack(spacing: 8) {
                            CampusIconBadge(systemImage: service.systemImage, diameter: 32)
                            Text(service.title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .campusCard(cornerRadius: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(service == .learning ? "pinned-learning-platforms" : "home-service-\(service.rawValue)")
                }
            }
            ForEach(CampusWebPage.catalog.filter { webPins.components(separatedBy: "\n").contains($0.id) }) { page in
                CampusWebPageRow(page: page).campusCard()
            }
        }
    }

    private var homeServices: [CampusService] {
        let defaults = pinned.split(separator: ",").compactMap { CampusService(rawValue: String($0)) }
        return learningPlatformsPinned ? defaults + [.learning] : defaults
    }

    private var campusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("校园卡")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CampusColors.muted)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 12) {
                NavigationLink(value: PocketRoute.service(.campusCardBalance)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(card.balance.map { SchoolCardProtocol.money($0.total) } ?? "查看本人余额").font(.headline).monospacedDigit()
                            Text("学校校园卡服务")
                                .font(.subheadline)
                                .foregroundStyle(CampusColors.muted)
                        }
                        Spacer(minLength: 8)
                        CampusIconBadge(systemImage: "wallet.bifold", diameter: 40)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home-card-balance")

                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    campusCardAction(.campusCardTopUp, title: "充值")
                    campusCardAction(.campusCardTransactions, title: "交易流水")
                }
                .controlSize(.large)
            }
            .padding(14)
            .campusCard()
        }
        .task { card.restore(section: .balance, month: nil, allowsSchoolLogin: false) }
    }

    private func campusCardAction(_ service: CampusService, title: String) -> some View {
        NavigationLink(value: PocketRoute.service(service)) {
            Label(title, systemImage: service.systemImage)
                .frame(maxWidth: .infinity)
        }
        .campusActionStyle(prominent: service == .campusCardTopUp)
    }

    private static let campusDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()
}

private struct CampusPage<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .frame(maxWidth: 540)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }
}

private struct PocketSettings: View {
    @ObservedObject var timetable: SchoolTimetableStore
    @AppStorage("pocket.preferredCampus") private var preferred = "唐岛湾"
    @AppStorage("pocket.todoPlacement") private var placement = "课表"
    @AppStorage("appearance.palette") private var palette = "蓝"
    @AppStorage("appearance.mode") private var mode = "跟随系统"
    @AppStorage("step1.overlay-install-check") private var updateCheckEnabled = false

    private let buildNumber =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    var body: some View {
        Form {
            Section("学校服务") {
                NavigationLink("学校账号") { SchoolAccountSettings(timetable: timetable) }
            }
            Section("校园偏好") {
                Picker("常用校区", selection: $preferred) {
                    ForEach(["唐岛湾","古镇口"], id: \.self) { Text($0).tag($0) }
                }
                Picker("日程待办位置", selection: $placement) {
                    ForEach(["课表","专注"], id: \.self) { Text($0).tag($0) }
                }
            }
            Section("外观") {
                Picker("配色", selection: $palette) {
                    ForEach(CampusColors.presets, id: \.self) { Text($0).tag($0) }
                }
                Picker("深浅色", selection: $mode) {
                    ForEach(["跟随系统","浅色","深色"], id: \.self) { Text($0).tag($0) }
                }
            }
            Section {
                NavigationLink("桌面小组件") {
                    List {
                        Text("长按 iPhone 主屏幕空白处，轻点“编辑”→“添加小组件”，搜索 UPC Pocket。")
                        Text("可选今日课表、本周课表、校园卡余额、电量和待办。请先在 App 中同步对应数据。")
                    }.navigationTitle("桌面小组件")
                }
                NavigationLink("校园官方网页") {
                    List(CampusWebPage.catalog) { page in CampusWebPageRow(page: page) }.navigationTitle("校园官方网页")
                }
                NavigationLink("关于 UPC Pocket") {
                    List {
                        LabeledContent("iOS 版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                        LabeledContent("构建号", value: buildNumber)
                        LabeledContent("移植依据", value: "Android 2.1.0")
                        ShareLink(item: "UPC Pocket iOS · 构建 " + buildNumber + "\n系统 " + UIDevice.current.systemVersion + "\n设备 " + UIDevice.current.model) {
                            Label("分享版本与设备诊断信息", systemImage: "square.and.arrow.up")
                        }
                        Text("使用 AltServer 安装下一版 IPA，并沿用原签名账号，即可覆盖更新。")
                    }.navigationTitle("关于 UPC Pocket")
                }
            }
            Section("自测") {
                Text(verbatim: "构建号 \(buildNumber)")
                    .monospacedDigit()
                    .accessibilityIdentifier("build-number")

                Toggle("覆盖安装测试", isOn: $updateCheckEnabled)
                    .accessibilityIdentifier("update-check-toggle")
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

enum CampusColors {
    static let page = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let border = Color(uiColor: .separator)
    static let text = Color(uiColor: .label)
    static let muted = Color(uiColor: .secondaryLabel)
    static let presets = ["蓝", "紫", "青", "绿", "琥珀", "玫红", "石墨"]
    static func palette(_ name: String) -> Color {
        switch name {
        case "紫": return adaptive(0x69518E, 0xD3B8FF)
        case "青": return adaptive(0x006B72, 0x83D4D8)
        case "绿": return adaptive(0x326B3E, 0x9BD7A3)
        case "琥珀": return adaptive(0x805600, 0xF4BD62)
        case "玫红": return adaptive(0x974469, 0xFEB1D0)
        case "石墨": return adaptive(0x49505B, 0xC4C6D2)
        default: return adaptive(0x43598E, 0xBACBFF)
        }
    }
    static var accent: Color { palette(UserDefaults.standard.string(forKey: "appearance.palette") ?? "蓝") }
    static let badge = adaptive(0xDCE2F9, 0x3F465A)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

struct CampusIconBadge: View {
    let systemImage: String
    var diameter: CGFloat = 38

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: diameter * 0.43, weight: .semibold))
            .foregroundStyle(CampusColors.muted)
            .frame(width: diameter, height: diameter)
            .background(CampusColors.badge, in: Circle())
            .accessibilityHidden(true)
    }
}

extension View {
    func campusCard(cornerRadius: CGFloat = 20) -> some View {
        background(CampusColors.card, in: RoundedRectangle(cornerRadius: cornerRadius))
    }

    @ViewBuilder func campusActionStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}
