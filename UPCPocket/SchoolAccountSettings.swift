import SwiftUI
import WebKit

@MainActor
enum CampusIdentity {
    private static let key = "campus.identity.store.v1"
    private(set) static var website: WKWebsiteDataStore = {
        let id = UserDefaults.standard.string(forKey:key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(id.uuidString, forKey:key)
        return WKWebsiteDataStore(forIdentifier:id)
    }()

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
        let old = website
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey:key)
        website = WKWebsiteDataStore(forIdentifier:id)
        await old.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince:.distantPast)
    }
}

struct SchoolAccountSettings: View {
    @ObservedObject var timetable: SchoolTimetableStore
    @State private var portal = false
    @State private var confirm = false
    @State private var clearing = false
    private struct LoginAttempt: Identifiable { let id: UUID }
    var body: some View {
        List {
            Section {
                if timetable.authenticated {
                    Label("学校账号已登录", systemImage: "checkmark.circle")
                } else {
                    Button("登录学校账号") { timetable.beginLogin() }
                        .accessibilityIdentifier("school-account.sign-in")
                        .disabled(clearing)
                }
                Button("打开数字石大") { portal = true }
                    .disabled(clearing)
            } footer: {
                Text("在学校页面输入账号和验证码。支持统一认证的校园服务可复用这次登录。")
            }
            Button("退出或切换学校账号", role:.destructive) { confirm = true }.disabled(clearing)
            if clearing { ProgressView("正在清除学校会话") }
        }.navigationTitle("学校账号")
        .confirmationDialog("清除此设备上的学校登录、课表缓存和校园卡会话？", isPresented:$confirm,titleVisibility:.visible) {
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
    }
}
