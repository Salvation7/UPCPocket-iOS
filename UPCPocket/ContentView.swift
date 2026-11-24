import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("services.learning-platforms.pinned") private var learningPlatformsPinned = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var tab: PocketTab = .home

    var body: some View {
        NavigationStack {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CampusColors.page.ignoresSafeArea())
                .safeAreaInset(edge: .bottom, spacing: 0) { dock }
                .toolbar(.hidden, for: .navigationBar)
        }
        .tint(CampusColors.accent)
    }

    @ViewBuilder private var page: some View {
        switch tab {
        case .home:
            CampusDashboard(learningPlatformsPinned: $learningPlatformsPinned) { tab = $0 }
        case .timetable:
            TimetableLandingPage(learningPlatformsPinned: $learningPlatformsPinned)
        case .services:
            CampusServicesView(learningPlatformsPinned: $learningPlatformsPinned)
        case .focus:
            FocusLandingPage()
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
        if reduceTransparency {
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
    @Binding var learningPlatformsPinned: Bool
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
                Text("课表同步待接入。")
                    .font(.subheadline)
                    .foregroundStyle(CampusColors.muted)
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

            CampusStatusCard(title: "待办", message: "待办功能尚未接入。")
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
                PocketSettings()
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
        }
    }

    private var homeServices: [CampusService] {
        let defaults: [CampusService] = [.electricity, .classrooms, .library, .secondClassroom]
        return learningPlatformsPinned ? defaults + [.learning] : defaults
    }

    private var campusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("校园卡")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CampusColors.muted)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("总余额").font(.headline)
                        Text("校园卡余额待接入。")
                            .font(.subheadline)
                            .foregroundStyle(CampusColors.muted)
                    }
                    Spacer(minLength: 8)
                    CampusIconBadge(systemImage: "wallet.bifold", diameter: 40)
                }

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

private struct TimetableLandingPage: View {
    @Binding var learningPlatformsPinned: Bool

    var body: some View {
        CampusPage {
            Text("课表").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) {
                CampusIconBadge(systemImage: "calendar", diameter: 46)
                Text("连接课表").font(.title3.bold())
                Text("课表同步尚未接入，可以从校园网页查看学校课表。")
                    .font(.subheadline)
                    .foregroundStyle(CampusColors.muted)

                NavigationLink {
                    CampusService.campusWeb.destination(learningPlatformsPinned: $learningPlatformsPinned)
                        .toolbar(.visible, for: .navigationBar)
                } label: {
                    Label("校园网页", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(CampusColors.badge, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .campusCard()
        }
    }
}

private struct FocusLandingPage: View {
    var body: some View {
        CampusPage {
            Text("专注").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ZStack {
                Circle().strokeBorder(CampusColors.border, lineWidth: 12)
                Image(systemName: "timer")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(CampusColors.accent)
            }
            .frame(width: 190, height: 190)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)

            Text("专注计时尚未接入。")
                .font(.subheadline)
                .foregroundStyle(CampusColors.muted)
                .frame(maxWidth: .infinity)

            CampusStatusCard(title: "日程待办", message: "日程待办尚未接入。")
        }
    }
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

private struct CampusStatusCard: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).foregroundStyle(CampusColors.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .campusCard()
    }
}

private struct PocketSettings: View {
    @AppStorage("step1.overlay-install-check") private var updateCheckEnabled = false

    private let buildNumber =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    var body: some View {
        Form {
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
    static let accent = adaptive(0x43598E, 0xBACBFF)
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
