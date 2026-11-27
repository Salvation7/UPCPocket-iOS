import SwiftUI
import SafariServices
import WebKit
import Security
import UIKit

struct CampusBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct CampusBrowserLink<Label: View>: View {
    let url: URL
    @ViewBuilder let label: () -> Label
    @State private var opened = false
    var body: some View {
        Button { opened = true } label: { label() }
            .sheet(isPresented: $opened) { CampusBrowser(url: url).ignoresSafeArea() }
    }
}

enum CampusOnlineFailure: LocalizedError {
    case login, changed, unavailable, storage
    var errorDescription: String? {
        switch self {
        case .login: return "请登录学校服务后重新读取。"
        case .changed: return "学校返回的数据格式有变化，请刷新或使用学校页面核对。"
        case .storage: return "无法恢复之前的学校登录，请解锁手机后重试。"
        case .unavailable: return "学校服务暂时无法访问，请检查校园网络并重试。"
        }
    }
}

private final class NoCampusRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum CampusServiceEntry {
    static let portal = URL(string: "https://portal.upc.edu.cn/")!
    static let forms = URL(string: "https://service.upc.edu.cn/v2/site/login")!
    static let shiguang = URL(string: "https://cas.upc.edu.cn/cas/login?service=http%3A%2F%2Fdekt.upc.edu.cn%2Fcaslogin.jsp")!
    static let shiguangList = URL(string: "https://dekt.upc.edu.cn/actvMng/actvMngFront!jumpActvCampListPageForWeb.action?page=1&oper=1")!
    static let signInHosts: Set<String> = ["cas.upc.edu.cn", "i.upc.edu.cn", "portal.upc.edu.cn"]

    static func httpsHost(_ url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }

    static func upgradeShiguangNavigation(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == "dekt.upc.edu.cn", parts.port == nil || parts.port == 80,
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        let keys = (parts.queryItems ?? []).map(\.name)
        switch parts.percentEncodedPath {
        case "/caslogin.jsp": guard keys == ["ticket"] else { return nil }
        case "/sysmng/login!loginByUserNoForCas.action": guard keys == ["userName"] else { return nil }
        case "/", "/index.jsp", "/web/index.html", "/actvMng/actvMngFront!jumpActvCampListPageForWeb.action":
            guard keys.isEmpty else { return nil }
        default: return nil
        }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
    }
}

// Stores only an expiring, verified business session. The campus password and
// the CAS cookies are never written to this store.
enum CampusSessionVault {
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "UPCPocket.campus-session.v1", kSecAttrAccount as String: name]
    }
    static func read<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        var request = query(key)
        request[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &data) == errSecSuccess, let data = data as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    static func save<Value: Encodable>(_ value: Value, key: String) throws {
        var request = query(key)
        let data = try JSONEncoder().encode(value)
        let fields = [kSecValueData as String: data]
        let status = SecItemUpdate(request as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            request[kSecValueData as String] = data
            request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw CampusOnlineFailure.storage }
        } else if status != errSecSuccess { throw CampusOnlineFailure.storage }
    }
    static func remove(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}

private struct CampusSessionCookie: Codable {
    let name: String
    let value: String
    let path: String
    let expires: Date
    init?(_ cookie: HTTPCookie, host: String) {
        guard [host, "." + host].contains(cookie.domain.lowercased()),
              cookie.name.range(of: #"^[!#$%&'*+.^_\x60|~A-Za-z0-9-]+$"#, options: .regularExpression) != nil,
              cookie.path.hasPrefix("/"), cookie.path.utf8.count <= 1024,
              cookie.value.utf8.count <= 8192,
              cookie.value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 }) else { return nil }
        name = cookie.name
        value = cookie.value
        path = cookie.path
        expires = min(cookie.expiresDate ?? .distantFuture, Date().addingTimeInterval(7 * 86400))
        guard expires > Date() else { return nil }
    }
    func matches(_ path: String) -> Bool {
        expires > Date() && (path == self.path || path.hasPrefix(self.path.hasSuffix("/") ? self.path : self.path + "/"))
    }
}

@MainActor
final class CampusReadSession: ObservableObject {
    let host: String
    @Published private(set) var generation = UUID()
    @Published private(set) var loggedIn = false
    private var cookies: [CampusSessionCookie] = []
    private var restored = false
    init(host: String) { self.host = host }
    static func clearSavedSessions() {
        for host in ["service.upc.edu.cn", "dekt.upc.edu.cn"] { CampusSessionVault.remove(host) }
    }

    func restore(verify: @MainActor (CampusReadSession) async throws -> Void) async {
        guard !loggedIn, !restored else { return }
        restored = true
        let store = CampusIdentity.website
        let values = CampusSessionVault.read([CampusSessionCookie].self, key: host)?.filter { $0.expires > Date() } ?? []
        guard !values.isEmpty else { return }
        let before = generation
        do { try await accept(values, store: store, verify: verify) }
        catch CampusOnlineFailure.login {
            if generation == before, store === CampusIdentity.website { end() }
        } catch {
            if generation == before { restored = false }
        }
    }

    func end() {
        CampusSessionVault.remove(host)
        cookies = []
        loggedIn = false
        generation = UUID()
    }
    func signIn(with values: [HTTPCookie], store: WKWebsiteDataStore,
                verify: @MainActor (CampusReadSession) async throws -> Void) async throws {
        let usable = Array(values.compactMap { CampusSessionCookie($0, host: host) }.prefix(32))
        try await accept(usable, store: store, verify: verify)
        try CampusSessionVault.save(usable, key: host)
    }
    private func accept(_ usable: [CampusSessionCookie], store: WKWebsiteDataStore,
                        verify: @MainActor (CampusReadSession) async throws -> Void) async throws {
        let initial = generation
        guard !usable.isEmpty else { throw CampusOnlineFailure.login }
        let candidate = CampusReadSession(host: host)
        candidate.cookies = usable
        try await verify(candidate)
        try Task.checkCancellation()
        guard initial == generation, store === CampusIdentity.website else { throw CampusOnlineFailure.login }
        cookies = usable
        loggedIn = true
        generation = UUID()
    }
    func read(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        var destination = URLComponents()
        destination.scheme = "https"
        destination.host = host
        destination.path = path
        destination.queryItems = query.isEmpty ? nil : query
        guard let url = destination.url else { throw CampusOnlineFailure.changed }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 22)
        let matches = cookies.filter { $0.matches(path) }.sorted { $0.path.count > $1.path.count }
        if !matches.isEmpty { request.setValue(matches.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        request.setValue("application/json,text/html;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let client = URLSession(configuration: configuration, delegate: NoCampusRedirect(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        let (stream, response) = try await client.bytes(for: request)
        guard let result = response as? HTTPURLResponse else { throw CampusOnlineFailure.unavailable }
        switch result.statusCode {
        case 200: break
        case 300..<400, 401, 403: throw CampusOnlineFailure.login
        default: throw CampusOnlineFailure.unavailable
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < 2_000_000 else { throw CampusOnlineFailure.changed }
            data.append(byte)
        }
        return data
    }
}

struct CampusServiceSignIn: View {
    @ObservedObject var session: CampusReadSession
    let entry: URL
    let verify: @MainActor (CampusReadSession) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = CampusIdentity.website
    @State private var currentHost = ""
    @State private var message: String?
    @State private var loading = true
    @State private var reload = UUID()
    @State private var attempt: UUID?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let message { Text(message).font(.footnote).padding(8) }
                if loading { ProgressView("正在打开学校登录").padding(8) }
                CampusSchoolBrowser(entry: entry, hosts: [session.host], website: store) { url in
                    loading = false
                    currentHost = url.host ?? ""
                } onError: { value in
                    loading = false
                    currentHost = ""
                    message = value
                }.id(reload)
            }
            .navigationTitle("学校登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(attempt == nil ? "完成登录" : "正在验证") { attempt = UUID() }
                        .disabled(currentHost != session.host || attempt != nil)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("重新加载", systemImage: "arrow.clockwise") {
                        message = nil; loading = true; currentHost = ""; reload = UUID()
                    }.disabled(attempt != nil)
                }
            }
        }
        .task(id: attempt) {
            guard attempt != nil else { return }
            defer { if !Task.isCancelled { attempt = nil } }
            let values = await store.httpCookieStore.allCookies()
            do {
                guard currentHost == session.host else { throw CampusOnlineFailure.login }
                try await session.signIn(with: values, store: store, verify: verify)
                dismiss()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

struct CampusSchoolPage: View {
    let entry: URL
    let title: String
    var item: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var loadID = UUID()
    @State private var status: String?
    @State private var loading = true
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let item {
                    HStack {
                        Text(item).font(.footnote)
                        Spacer()
                        Button(copied ? "已复制" : "复制事项名称") {
                            UIPasteboard.general.string = item
                            copied = true
                        }.font(.footnote.weight(.medium))
                    }.padding(10)
                    Text("完成学校登录后，在校方网页选择该事项并提交。").font(.caption).padding(.bottom, 8)
                }
                if loading { ProgressView("正在打开学校网页").padding(8) }
                if let status { Text(status).font(.footnote).padding(8) }
                CampusSchoolBrowser(entry: entry, hosts: Set(entry.host.map { [$0] } ?? []), website: CampusIdentity.website) { _ in
                    loading = false
                    status = nil
                } onError: { message in
                    loading = false
                    status = message
                }.id(loadID)
            }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重试", systemImage: "arrow.clockwise") { status = nil; loading = true; loadID = UUID() }
                }
            }
        }
    }
}

struct CampusSchoolBrowser: UIViewRepresentable {
    let entry: URL
    let hosts: Set<String>
    let website: WKWebsiteDataStore
    var signInHosts = CampusServiceEntry.signInHosts
    let onLoad: (URL) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = website
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: entry, timeoutInterval: 24))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.owner = self }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) { web.navigationDelegate = nil; web.stopLoading() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var owner: CampusSchoolBrowser
        init(_ owner: CampusSchoolBrowser) { self.owner = owner }
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if owner.hosts.contains("dekt.upc.edu.cn"), action.request.httpMethod == "GET",
               let secure = CampusServiceEntry.upgradeShiguangNavigation(url) {
                decisionHandler(.cancel)
                view.load(URLRequest(url: secure, timeoutInterval: 24))
                return
            }
            guard let host = CampusServiceEntry.httpsHost(url),
                  owner.hosts.contains(host) || owner.signInHosts.contains(host) else {
                decisionHandler(.cancel)
                owner.onError("学校页面跳转到了其他网站。请从学校入口重新打开。")
                return
            }
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                if action.request.httpMethod == "GET" { view.load(action.request) }
            } else { decisionHandler(.allow) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let url = webView.url { owner.onLoad(url) }
        }
        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                decisionHandler(.cancel)
                owner.onError("学校页面返回 HTTP \(http.statusCode)。请检查网络后重试。")
            } else { decisionHandler(.allow) }
        }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { owner.onError("网页已关闭，请重试。") }
        private func failed(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorServerCertificateHasBadDate {
                owner.onError("学校网页的 HTTPS 证书已过期或尚未生效。")
            } else if ns.code != NSURLErrorCancelled && (ns.domain != "WebKitErrorDomain" || ns.code != 102) {
                owner.onError("无法连接到学校页面，请检查校园网或已登录的学校 WebVPN 后重试。")
            }
        }
    }
}
