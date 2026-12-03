import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("services.learning-platforms.pinned") private var learningPlatformsPinned = false
    @AppStorage("appearance.style") private var style = "轻量玻璃"
    @AppStorage("appearance.palette") private var palette = "蓝"
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var tab: PocketTab = .home
    @State private var routes: [PocketWidgetKind] = []
    @State private var timetableGrid = false
    @AppStorage("appearance.mode") private var mode = "跟随系统"
    @StateObject private var timetable = SchoolTimetableStore()
    @StateObject private var tasks = PocketTaskStore()
    @StateObject private var focus = PocketFocusStore()

    var body: some View {
        NavigationStack(path: $routes) {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CampusColors.page.ignoresSafeArea())
                .safeAreaInset(edge: .bottom, spacing: 0) { dock }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: PocketWidgetKind.self) { kind in
                    switch kind {
                    case .tasks: PocketTasksView(store: tasks).toolbar(.visible, for: .navigationBar)
                    case .power: NativePowerView().toolbar(.visible, for: .navigationBar)
                    case .balance: SchoolCardView().toolbar(.visible, for: .navigationBar)
                    case .today, .week: SchoolTimetableView(store: timetable, grid: $timetableGrid).environmentObject(tasks)
                    }
                }
        }
        .tint(CampusColors.palette(palette))
        .preferredColorScheme(mode == "深色" ? .dark : mode == "浅色" ? .light : nil)
        .onReceive(timetable.$cache) { PocketWidgetBridge.publishTimetable($0) }
        .onOpenURL { url in
            guard let kind = PocketWidgetKind(url: url) else { return }
            switch kind {
            case .today:
                routes = []
                tab = .home
            case .week:
                routes = []
                timetable.selectCurrentWeek()
                timetableGrid = true
                tab = .timetable
            case .tasks, .power, .balance:
                tab = .home
                routes = [kind]
            }
        }
    }

    @ViewBuilder private var page: some View {
        switch tab {
        case .home:
            CampusDashboard(learningPlatformsPinned: $learningPlatformsPinned, timetable: timetable, tasks: tasks) { tab = $0 }
        case .timetable:
            SchoolTimetableView(store: timetable, grid: $timetableGrid).environmentObject(tasks)
        case .services:
            CampusServicesView(learningPlatformsPinned: $learningPlatformsPinned)
        case .focus:
            PocketFocusView(store: focus).environmentObject(tasks)
        }
    }

    private var dock: some View {
        let buttons = HStack(spacing: 0) {
            ForEach(PocketTab.allCases) { item in
                Button {
                    tab = item
                } label: {
                    Image(systemName: item.symbol(selected: tab == item))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(tab == item ? CampusColors.accent : CampusColors.muted)
                        .frame(width: 42, height: 42)
                        .background {
                            if tab == item { Circle().fill(CampusColors.badge) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
                .accessibilityIdentifier(item.accessibilityID)
            }
        }
        .padding(4)

        return dockSurface(for: buttons)
            .frame(maxWidth: 580)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("主导航")
    }

    @ViewBuilder
    private func dockSurface(for content: some View) -> some View {
        if reduceTransparency || style == "实色" {
            content
                .background(CampusColors.card, in: Capsule())
                .overlay { Capsule().strokeBorder(CampusColors.border, lineWidth: 1) }
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(CampusColors.border, lineWidth: 1) }
                .shadow(color: .black.opacity(0.10), radius: 10, y: 5)
        }
    }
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

    func symbol(selected: Bool) -> String {
        switch self {
        case .home: selected ? "house.fill" : "house"
        case .timetable: "calendar"
        case .services: "square.grid.3x3.fill"
        case .focus: selected ? "timer" : "stopwatch"
        }
    }
}

private struct CampusDashboard: View {
    @AppStorage("home.webPins") private var webPins = ""
    @AppStorage("home.pinnedServices") private var pinned = CampusService.initialPins
    @ObservedObject private var card = SchoolCardStore.shared
    @Binding var learningPlatformsPinned: Bool
    @ObservedObject var timetable: SchoolTimetableStore
    @ObservedObject var tasks: PocketTaskStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let selectTab: (PocketTab) -> Void

    var body: some View {
        CampusPage {
            header

            VStack(alignment: .leading, spacing: 7) {
                Text("今日课程")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("today-courses")
                TimetableTodaySummary(store: timetable)
                if !timetable.authenticated {
                    NavigationLink {
                        SchoolAccountSettings(timetable: timetable).toolbar(.visible, for: .navigationBar)
                    } label: { Label("学校账号", systemImage: "person.crop.circle") }
                        .accessibilityIdentifier("home-school-account")
                }
                Button("查看课表") { selectTab(.timetable) }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CampusColors.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .campusCard()

            PocketTaskSummary(store: tasks)
            shortcuts
            campusCard
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "UPC POCKET")
                    .font(.caption.weight(.semibold))
                    .tracking(1.3)
                    .foregroundStyle(CampusColors.accent)
                    .accessibilityIdentifier("home-brand")
                TimelineView(.everyMinute) { context in
                    Text(verbatim: Self.campusDate.string(from: context.date))
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            NavigationLink {
                PocketSettings(timetable: timetable)
            } label: {
                CampusIconBadge(systemImage: "gearshape", diameter: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
            .accessibilityIdentifier("home-settings")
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
                    NavigationLink {
                        service.destination(learningPlatformsPinned: $learningPlatformsPinned)
                            .toolbar(.visible, for: .navigationBar)
                    } label: {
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
                NavigationLink {
                    SchoolCardView()
                        .toolbar(.visible, for: .navigationBar)
                } label: {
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
            }
            .padding(14)
            .campusCard()
        }
        .task { card.restore(section: .balance, month: nil, allowsSchoolLogin: false) }
    }

    private func campusCardAction(_ service: CampusService, title: String) -> some View {
        NavigationLink {
            service.destination(learningPlatformsPinned: $learningPlatformsPinned)
                .toolbar(.visible, for: .navigationBar)
        } label: {
            Label(title, systemImage: service.systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 6)
                .background(service == .campusCardTopUp ? CampusColors.badge : Color.clear, in: Capsule())
                .overlay { Capsule().strokeBorder(CampusColors.border, lineWidth: 1) }
        }
        .buttonStyle(.plain)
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
                .foregroundStyle(CampusColors.text)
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
    @AppStorage("appearance.style") private var style = "轻量玻璃"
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
                Picker("界面风格", selection: $style) {
                    ForEach(["轻量玻璃", "实色"], id: \.self) { Text($0).tag($0) }
                }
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
        .scrollContentBackground(.hidden)
        .background(CampusColors.page.ignoresSafeArea())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

enum CampusColors {
    static let page = adaptive(0xFAF8FF, 0x131419)
    static let card = adaptive(0xF4F3FA, 0x1B1C21)
    static let border = adaptive(0xD6D7DF, 0x34353D)
    static let text = adaptive(0x191A20, 0xE5E3EC)
    static let muted = adaptive(0x4A4B56, 0xC6C5D0)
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
    static let search = adaptive(0xE8E7EF, 0x292B34)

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
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background(CampusColors.card, in: shape)
            .overlay { shape.strokeBorder(CampusColors.border, lineWidth: 1) }
    }
}
