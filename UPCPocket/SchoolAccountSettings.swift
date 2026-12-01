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
    private enum Connection: String, CaseIterable, Identifiable {
        case portal = "e 站通", shiguang = "石光", card = "校园卡"
        var id: Self { self }
    }
    private struct LoginAttempt: Identifiable { let id: UUID }

    @ObservedObject var timetable: SchoolTimetableStore
    @ObservedObject private var card = SchoolCardStore.shared
    @ObservedObject private var portalSession = CampusReadSession.portal
    @ObservedObject private var shiguangSession = CampusReadSession.shiguang
    @State private var portal = false
    @State private var confirm = false
    @State private var clearing = false
    @State private var linkAfterSchoolLogin = false
    @State private var queuedConnections: [Connection] = []
    @State private var connection: Connection?
    @State private var skippedConnection = false

    var body: some View {
        List {
            Section {
                if timetable.authenticated {
                    Label("学校账号已登录", systemImage: "checkmark.circle")
                    if Connection.allCases.contains(where: { !isConnected($0) }) {
                        Button("关联其他校园服务", action: linkRemainingServices)
                            .disabled(clearing)
                    }
                } else {
                    Button("登录学校账号") {
                        linkAfterSchoolLogin = true
                        timetable.beginLogin()
                    }
                        .accessibilityIdentifier("school-account.sign-in")
                        .disabled(clearing)
                }
                Button("打开数字石大") { portal = true }
                    .disabled(clearing)
            } footer: {
                Text("在学校页面完成统一认证后，App 会尝试用这次会话关联校园服务。")
            }
            Section("校园服务") {
                ForEach(Connection.allCases) { service in
                    connectionRow(service)
                        .accessibilityIdentifier("school-account.connection.\(service)")
                }
                if !card.authenticated, let message = card.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("退出或切换学校账号", role:.destructive) { confirm = true }.disabled(clearing)
            if clearing { ProgressView("正在清除学校会话") }
        }.navigationTitle("学校账号")
        .task {
            card.restore(section: .balance, month: nil)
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
        }), onDismiss: {
            guard linkAfterSchoolLogin else { return }
            linkAfterSchoolLogin = false
            if timetable.authenticated { linkRemainingServices() }
        }) { attempt in
            TimetableLoginSheet(store: timetable, id: attempt.id).id(attempt.id)
        }
        .sheet(item: $connection, onDismiss: connectionDismissed) { service in
            switch service {
            case .portal:
                CampusServiceSignIn(session: portalSession, entry: CampusServiceEntry.forms,
                                    verify: NativePortalView.verify, automaticallyVerify: true,
                                    skip: skipAction(for: service))
            case .shiguang:
                CampusServiceSignIn(session: shiguangSession, entry: CampusServiceEntry.shiguang,
                                    verify: NativeShiguangView.verify, automaticallyVerify: true,
                                    skip: skipAction(for: service))
            case .card:
                SchoolCardAccountSignIn { token in
                    card.login(token, section: .balance, month: nil)
                    connection = nil
                }
            }
        }
    }

    @ViewBuilder private func connectionRow(_ service: Connection) -> some View {
        if isConnected(service) {
            LabeledContent(service.rawValue, value: "已连接")
        } else {
            Button {
                queuedConnections.removeAll()
                connection = service
            } label: {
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

    private func linkRemainingServices() {
        queuedConnections = Connection.allCases.filter { !isConnected($0) }
        connection = queuedConnections.first
    }

    private func skipAction(for service: Connection) -> (() -> Void)? {
        guard queuedConnections.first == service else { return nil }
        return {
            skippedConnection = true
            connection = nil
        }
    }

    private func connectionDismissed() {
        guard let previous = queuedConnections.first else { return }
        let shouldContinue = skippedConnection || isConnected(previous)
        skippedConnection = false
        if shouldContinue {
            queuedConnections.removeFirst()
            connection = queuedConnections.first
        } else {
            queuedConnections.removeAll()
        }
    }
}
