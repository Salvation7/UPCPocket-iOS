import SwiftUI
import WebKit

@MainActor
final class CampusIdentity: ObservableObject {
    static let shared = CampusIdentity()
    private static let key = "campus.identity.store.v1"
    private static let loginKey = "campus.identity.login.v1"
    @Published private(set) var login = UserDefaults.standard.string(forKey: loginKey).flatMap(UUID.init(uuidString:))

    private init() {}

    private(set) static var website: WKWebsiteDataStore = {
        let id = UserDefaults.standard.string(forKey:key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(id.uuidString, forKey:key)
        return WKWebsiteDataStore(forIdentifier:id)
    }()

    static func rememberLogin(in store: WKWebsiteDataStore) {
        guard store === website else { return }
        let login = UUID()
        UserDefaults.standard.set(login.uuidString, forKey: loginKey)
        shared.login = login
    }

    static func clearCardWebsiteData() async {
        let store = website
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let domains = await store.dataRecords(ofTypes: types)
        let card = domains.filter { $0.displayName == SchoolCardProtocol.host }
        await store.removeData(ofTypes: types, for: card)
        for cookie in await store.httpCookieStore.allCookies()
        where cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == SchoolCardProtocol.host {
            await store.httpCookieStore.deleteCookie(cookie)
        }
    }

    static func clear() async {
        CampusReadSession.clearSavedSessions()
        UserDefaults.standard.removeObject(forKey: loginKey)
        shared.login = nil
        let old = website
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey:key)
        website = WKWebsiteDataStore(forIdentifier:id)
        await old.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince:.distantPast)
    }
}

struct SchoolAccountSettings: View {
    private enum Connection: String, CaseIterable, Identifiable {
        case portal = "e 站通", shiguang = "石光", card = "校园卡"
        var id: Self { self }
    }
    private struct LoginAttempt: Identifiable { let id: UUID }

    @ObservedObject var timetable: SchoolTimetableStore
    @ObservedObject private var school = CampusIdentity.shared
    @ObservedObject private var card = SchoolCardStore.shared
    @ObservedObject private var portalSession = CampusReadSession.portal
    @ObservedObject private var shiguangSession = CampusReadSession.shiguang
    @State private var portal = false
    @State private var confirm = false
    @State private var clearing = false
    @State private var connection: Connection?

    var body: some View {
        List {
            Section {
                if school.login != nil || timetable.authenticated {
                    Label("已保存学校会话", systemImage: "checkmark.circle")
                }
                Button(school.login == nil ? "登录学校账号" : "刷新学校统一认证") { timetable.beginLogin() }
                    .accessibilityIdentifier("school-account.sign-in")
                    .disabled(clearing)
                Button("打开数字石大") { portal = true }
                    .disabled(clearing)
            } footer: {
                Text("课表、成绩、e 站通、石光和校园卡会优先使用本机的学校会话。会话过期或学校要求验证时，按校方页面提示操作。")
            }
            Section("校园服务") {
                ForEach(Connection.allCases) { service in
                    connectionRow(service)
                        .accessibilityIdentifier("school-account.connection.\(service)")
                    if service == .card && !card.authenticated {
                        if card.busy { ProgressView("正在验证校园卡登录") }
                        else if let message = card.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            Button("退出或切换学校账号", role:.destructive) { confirm = true }.disabled(clearing)
            if clearing { ProgressView("正在清除学校会话") }
        }.navigationTitle("学校账号")
        .task {
            card.restore(section: .balance, month: nil, allowsSchoolLogin: false)
            await portalSession.restore(verify: NativePortalView.verify)
            await shiguangSession.restore(verify: NativeShiguangView.verify)
        }
        .confirmationDialog("清除此设备上的学校登录、校园服务会话和课表缓存？", isPresented:$confirm,titleVisibility:.visible) {
            Button("退出学校账号",role:.destructive) {
                clearing = true
                timetable.logout()
                SchoolCardStore.shared.logout()
                Task { await CampusIdentity.clear(); clearing = false }
            }
        }
        .sheet(isPresented: $portal) { CampusSchoolPage(entry: CampusServiceEntry.portal, title: "数字石大") }
        .sheet(item: Binding(get: { timetable.loginID.map(LoginAttempt.init) }, set: { value in
            if value == nil, let id = timetable.loginID { timetable.cancelLogin(id) }
        })) { attempt in
            TimetableLoginSheet(store: timetable, id: attempt.id).id(attempt.id)
        }
        .sheet(item: $connection) { service in
            switch service {
            case .portal:
                NativePortalView.schoolSignIn()
            case .shiguang:
                CampusServiceSignIn(session: shiguangSession, entry: CampusServiceEntry.shiguang,
                                    verify: NativeShiguangView.verify, shouldVerify: NativeShiguangView.isBusinessPage)
            case .card:
                SchoolCardAccountSignIn { result in
                    card.login(result, section: .balance, month: nil)
                    connection = nil
                }
            }
        }
    }

    @ViewBuilder private func connectionRow(_ service: Connection) -> some View {
        if isConnected(service) {
            LabeledContent(service.rawValue, value: "已连接")
        } else {
            Button { connection = service } label: {
                HStack {
                    Text(service.rawValue)
                    Spacer()
                    Text("连接")
                }
            }.disabled(clearing || (service == .card && card.busy))
        }
    }

    private func isConnected(_ service: Connection) -> Bool {
        switch service {
        case .portal: return portalSession.loggedIn
        case .shiguang: return shiguangSession.loggedIn
        case .card: return card.authenticated
        }
    }
}
