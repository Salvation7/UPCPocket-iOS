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

    static func clear() async {
        let old = website
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey:key)
        website = WKWebsiteDataStore(forIdentifier:id)
        await old.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince:.distantPast)
    }
}

struct SchoolAccountSettings: View {
    @ObservedObject var timetable: SchoolTimetableStore
    @State private var login = false
    @State private var confirm = false
    @State private var clearing = false
    var body: some View {
        List {
            Section {
                Button("打开学校统一身份认证") { login = true }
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
        .sheet(isPresented:$login) {
            NavigationStack {
                SchoolAccountBrowser().navigationTitle("数字石大").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { login = false } }
            }
        }
    }
}

private struct SchoolAccountBrowser: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context:Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = CampusIdentity.website
        let web = WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url:URL(string:"https://i.upc.edu.cn/")!))
        return web
    }
    func updateUIView(_ view:WKWebView,context:Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            let allowed = url?.scheme == "https" && url?.user == nil && url?.password == nil &&
                (url?.port == nil || url?.port == 443) && ["i.upc.edu.cn","cas.upc.edu.cn"].contains(url?.host ?? "")
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}
