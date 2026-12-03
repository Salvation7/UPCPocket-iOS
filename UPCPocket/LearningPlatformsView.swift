import SwiftUI

struct CampusServicesView: View {
    @AppStorage("home.pinnedServices") private var pinned = CampusService.initialPins
    @Binding var learningPlatformsPinned: Bool
    @State private var query = ""
    @State private var filter: CampusServiceCategory = .all

    private var searchTerm: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchedServices: [CampusService] {
        CampusService.allCases.filter { service in
            let includedInFilter = filter == .all || filter == service.category
            let matchesQuery = searchTerm.isEmpty || [service.title, service.summary, service.category.rawValue]
                .contains { $0.localizedCaseInsensitiveContains(searchTerm) }
            return includedInFilter && matchesQuery && filter != .official
        }
    }

    private var matchedWebPages: [CampusWebPage] {
        guard filter == .official || (filter == .all && !searchTerm.isEmpty) else { return [] }
        return CampusWebPage.catalog.filter { page in
            searchTerm.isEmpty || [page.title, page.summary]
                .contains { $0.localizedCaseInsensitiveContains(searchTerm) }
        }
    }

    var body: some View {
        let services = matchedServices
        let pages = matchedWebPages
        List {
            if services.isEmpty && pages.isEmpty {
                ContentUnavailableView.search(text: searchTerm)
            }
            ForEach(CampusServiceCategory.allCases.dropFirst()) { category in
                let sectionServices = services.filter { $0.category == category }
                if !sectionServices.isEmpty {
                    Section(category.sectionTitle) {
                        ForEach(sectionServices) { service in serviceRow(service) }
                    }
                }
            }
            if !pages.isEmpty {
                Section("校园官方网页") {
                    ForEach(pages) { page in CampusWebPageRow(page: page) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("校园服务")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索服务")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("服务分类", selection: $filter) {
                        ForEach(CampusServiceCategory.allCases) { category in
                            Text(category.rawValue).tag(category)
                        }
                    }
                } label: {
                    Label("筛选服务", systemImage: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityValue(filter.rawValue)
            }
        }
    }

    private func serviceRow(_ service: CampusService) -> some View {
        let saved = pinned.split(separator: ",").map(String.init)
        let isPinned = service == .learning ? learningPlatformsPinned : saved.contains(service.rawValue)
        return HStack(spacing: 2) {
            NavigationLink(value: PocketRoute.service(service)) {
                CampusServiceRowLabel(title: service.title, summary: service.summary, systemImage: service.systemImage)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(service.title)
            .accessibilityHint(service.summary)
            .accessibilityIdentifier(service.accessibilityIdentifier)

            Button {
                if service == .learning { learningPlatformsPinned.toggle() }
                else {
                    var updated = saved.filter { $0 != service.rawValue }
                    if !isPinned { updated.append(service.rawValue) }
                    pinned = updated.joined(separator: ",")
                }
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(isPinned ? CampusColors.accent : CampusColors.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isPinned ? "从首页移除" + service.title : "固定到首页" + service.title)
            .accessibilityIdentifier("service-pin-" + service.accessibilityIdentifier)
        }
    }
}

fileprivate enum CampusServiceCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case study = "学习与空间"
    case life = "校园生活"
    case growth = "校务与成长"
    case official = "官方网页"

    var id: Self { self }
    var sectionTitle: String { self == .official ? "校园官方网页" : rawValue }
}

enum CampusService: String, CaseIterable, Identifiable {
    static let initialPins = "electricity,classrooms,library,secondClassroom"
    case learning, classrooms, library, grades
    case electricity, campusCardBalance, campusCardTopUp, campusCardTransactions
    case campusMap, directory, secondClassroom, servicePortal
    case campusWeb, sports, swimming

    var id: Self { self }

    var title: String {
        switch self {
        case .sports: "体育馆预约"
        case .swimming: "游泳馆预约"
        case .learning: "学习平台"
        case .classrooms: "空闲教室"
        case .library: "图书馆"
        case .grades: "成绩与学分"
        case .electricity: "电费"
        case .campusCardBalance: "校园卡余额"
        case .campusCardTopUp: "校园卡充值"
        case .campusCardTransactions: "校园卡流水"
        case .campusMap: "校园地图"
        case .directory: "校园通讯录"
        case .secondClassroom: "石光"
        case .servicePortal: "e站通"
        case .campusWeb: "校园官方网页"
        }
    }

    var summary: String {
        switch self {
        case .sports: "场地与场次"
        case .swimming: "唐岛湾 · 预约泳池时段"
        case .learning: "课程平台 · 网页登录"
        case .classrooms: "按校区、教学楼和节次查询"
        case .library: "座位预约与图书馆官网"
        case .grades: "按学期查询课程成绩与学分"
        case .electricity: "唐岛湾 / 古镇口"
        case .campusCardBalance: "学校校园卡服务"
        case .campusCardTopUp: "本人校园卡 · 微信充值"
        case .campusCardTransactions: "收支与账单"
        case .campusMap: "地点搜索 · 步行与骑行路线"
        case .directory: "办事窗口、电话和地址"
        case .secondClassroom: "活动、我的参与与学分"
        case .servicePortal: "事项指南、待处理与我的在办"
        case .campusWeb: "校历、课表和常用入口"
        }
    }

    var systemImage: String {
        switch self {
        case .sports: "sportscourt"
        case .swimming: "figure.pool.swim"
        case .learning: "graduationcap"
        case .classrooms: "door.left.hand.open"
        case .library: "book.fill"
        case .grades: "list.bullet.clipboard"
        case .electricity: "bolt.fill"
        case .campusCardBalance: "wallet.bifold"
        case .campusCardTopUp: "creditcard.fill"
        case .campusCardTransactions: "list.bullet.rectangle.portrait"
        case .campusMap: "map.fill"
        case .directory: "person.crop.rectangle"
        case .secondClassroom: "chart.line.uptrend.xyaxis"
        case .servicePortal: "building.columns.fill"
        case .campusWeb: "globe"
        }
    }

    fileprivate var category: CampusServiceCategory {
        switch self {
        case .learning, .classrooms, .library, .grades: .study
        case .electricity, .sports, .swimming, .campusCardBalance, .campusCardTopUp, .campusCardTransactions: .life
        case .campusMap, .directory, .secondClassroom, .servicePortal: .growth
        case .campusWeb: .official
        }
    }

    fileprivate var accessibilityIdentifier: String {
        switch self {
        case .learning: "learning-platforms"
        case .directory: "campus-directory"
        default: "campus-service-\(rawValue)"
        }
    }

    @ViewBuilder
    func destination(learningPlatformsPinned: Binding<Bool>) -> some View {
        switch self {
        case .learning:
            LearningPlatformsView(isPinned: learningPlatformsPinned)
        case .directory:
            CampusDirectoryView()
        case .campusCardBalance:
            SchoolCardView()
        case .campusWeb:
            CampusWebPagesView(title: title, description: nil, pages: CampusWebPage.catalog)
        case .classrooms: NativeClassroomView()
        case .library: NativeLibrarySeatsView()
        case .grades: SchoolGradesView()
        case .electricity: NativePowerView()
        case .campusMap: CampusMapView()
        case .campusCardTopUp: SchoolCardView(section: .recharge)
        case .campusCardTransactions: SchoolCardView(section: .history)
        case .secondClassroom: NativeShiguangView()
        case .servicePortal: NativePortalView()
        case .sports: CampusSportsView(pool: false)
        case .swimming: CampusSportsView(pool: true)
        }
    }
}

private struct CampusServiceRowLabel: View {
    let title: String
    let summary: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            CampusIconBadge(systemImage: systemImage, diameter: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(CampusColors.text)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(CampusColors.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct CampusWebPagesView: View {
    let title: String
    let description: String?
    let pages: [CampusWebPage]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let description {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(CampusColors.muted)
                        .padding(.bottom, 4)
                }
                ForEach(pages) { page in
                    CampusWebPageRow(page: page)
                        .campusCard()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(CampusColors.page.ignoresSafeArea())
        .navigationTitle(title)
    }
}

struct CampusWebPageRow: View {
    @AppStorage("home.webPins") private var webPins = ""
    let page: CampusWebPage

    var body: some View {
        if let url = URL(string: page.address) {
            HStack(spacing: 0) {
                CampusBrowserLink(url: url, schoolPageTitle: page.title) {
                    CampusServiceRowLabel(title: page.title, summary: page.summary, systemImage: page.systemImage)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
                Spacer(minLength: 0)
                let pinned = webPins.components(separatedBy: "\n").contains(page.id)
                Button {
                    var ids = webPins.components(separatedBy: "\n").filter { !$0.isEmpty && $0 != page.id }
                    if !pinned { ids.append(page.id) }
                    webPins = ids.joined(separator: "\n")
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel((pinned ? "从首页移除" : "固定到首页") + page.title)
            }
        }
    }
}

struct CampusWebPage: Identifiable {
    let title: String
    let summary: String
    let systemImage: String
    let address: String

    var id: String { address }

    // Browser entry points from the upstream 2.1.0 catalog and the university website.
    static let timetable = Self(title: "课表", summary: "学校周课表", systemImage: "calendar", address: "https://app.upc.edu.cn/site/weekschedule/index")
    static let classrooms = Self(title: "空闲教室查询", summary: "两校区", systemImage: "door.left.hand.open", address: "https://app.upc.edu.cn/freeclass/wap/default/all")
    static let librarySeats = Self(title: "图书馆座位系统", summary: "学校登录", systemImage: "book.fill", address: "https://libspace.upc.edu.cn/libseat/")
    static let libraryHome = Self(title: "图书馆官网", summary: "馆藏与读者服务", systemImage: "books.vertical", address: "https://library.upc.edu.cn/")
    static let calendar = Self(title: "校历", summary: "教务处学年安排", systemImage: "calendar", address: "https://jwc.upc.edu.cn/603/list.htm")
    static let academic = Self(title: "教务系统", summary: "学校登录", systemImage: "graduationcap", address: CampusServiceEntry.academicLogin.absoluteString)
    static let digitalCampus = Self(title: "数字石大", summary: "学校门户", systemImage: "square.grid.3x3", address: "https://i.upc.edu.cn/")
    static let academicOffice = Self(title: "教务处官网", summary: "教务通知与办事指南", systemImage: "building.columns", address: "https://jwc.upc.edu.cn/")
    static let schools = Self(title: "学院官网", summary: "教学科研单位", systemImage: "globe", address: "https://www.upc.edu.cn/jxkydw.htm")
    static let tangdaowanPower = Self(title: "唐岛湾剩余电量", summary: "原生查询 · 选楼＋房间号", systemImage: "bolt.fill", address: "http://dfcz.upc.edu.cn/ShiYou/Default.aspx?code=0")
    static let guzhenkouPower = Self(title: "古镇口电费", summary: "学校查询页 · 免微信占位", systemImage: "bolt.fill", address: "https://gzkdf.upc.edu.cn/acmswx/index.aspx?code=0")
    static let secondClassroom = Self(title: "石光", summary: "学校第二课堂平台", systemImage: "chart.line.uptrend.xyaxis", address: "https://dekt.upc.edu.cn/")
    static let servicePortal = Self(title: "e站通", summary: "事项指南、待处理与我的在办", systemImage: "building.columns.fill", address: "https://service.upc.edu.cn/")
    static let universityHome = Self(title: "学校官网", summary: "从首页的“校园地图”入口查看", systemImage: "map", address: "https://www.upc.edu.cn/")

    static let catalog: [Self] = [
        timetable, classrooms, librarySeats, calendar, academic,
        digitalCampus, academicOffice, schools, tangdaowanPower, guzhenkouPower
    ]
}

struct LearningPlatformsView: View {
    @Binding var isPinned: Bool

    var body: some View {
        List {
            Section {
                Toggle("固定到首页", isOn: $isPinned)
                    .accessibilityIdentifier("pin-learning-platforms")
            } footer: {
                Text("课程平台的登录在各自的网页内完成。")
            }

            ForEach(Self.groups.indices, id: \.self) { index in
                Section {
                    ForEach(Self.groups[index]) { entry in
                        if let url = URL(string: entry.address) {
                            CampusBrowserLink(url: url) {
                                HStack {
                                    Text(entry.title)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.footnote)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityIdentifier("learning-link-\(entry.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("学习平台")
    }

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let address: String
    }

    // Catalog follows the public links in Android UPC Pocket v2.1.0.
    private static let groups: [[Entry]] = [
        [
            Entry(id: "zhidao", title: "知到（智慧树）", address: "https://passport.zhihuishu.com/login"),
            Entry(id: "weizhen", title: "惟真学堂", address: "https://upcwzedu.zhihuishu.com/")
        ],
        [
            Entry(id: "yuketang", title: "雨课堂", address: "https://www.yuketang.cn/web")
        ],
        [
            Entry(id: "ketangpai", title: "课堂派", address: "https://www.ketangpai.com/")
        ],
        [
            Entry(id: "upc", title: "石大云课堂", address: "https://learn.upc.edu.cn/meol/index.do"),
            Entry(
                id: "upc-help",
                title: "校外访问帮助",
                address: "https://appnic.upc.edu.cn/_s457/2026/0107/c25391a278495/page.psp"
            )
        ]
    ]
}
