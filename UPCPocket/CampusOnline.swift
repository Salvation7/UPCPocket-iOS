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

/// 校方站点统一使用 `upc.edu.cn` 及其子域名。学校部分站点证书过期时，
/// 内嵌浏览器接受系统交来的服务器信任对象，让校方页面继续加载。
enum CampusServerTrust {
    static func isUniversityHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == "upc.edu.cn" || normalized.hasSuffix(".upc.edu.cn")
    }

    static func complete(_ challenge: URLAuthenticationChallenge,
                         _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              isUniversityHost(space.host),
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// 校方部分网页会 302 到微信 OAuth。唐岛湾电费实测表明这些页面只检查
/// `code` 是否存在、不校验其值，用占位值即可回到正常页面。
enum CampusWeChatBypass {
    static let neutralCodes = ["0", "app"]

    static func isOAuth(_ url: URL) -> Bool {
        url.host?.lowercased() == "open.weixin.qq.com"
    }

    static func isWeChatWall(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: " ", with: "")
        return compact.contains("请在微信客户端打开") || compact.contains("请在微信中打开")
    }

    static func retryURL(for url: URL, code: String) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(),
              CampusServerTrust.isUniversityHost(host) else { return nil }
        var items = parts.queryItems ?? []
        items.removeAll { $0.name.lowercased() == "code" }
        items.append(URLQueryItem(name: "code", value: code))
        parts.queryItems = items
        return parts.url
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

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
}

enum CampusServiceEntry {
    static let portal = URL(string: "https://portal.upc.edu.cn/")!
    static let forms = URL(string: "https://service.upc.edu.cn/v2/site/login")!
    static let shiguang = URL(string: "https://cas.upc.edu.cn/cas/login?service=http%3A%2F%2Fdekt.upc.edu.cn%2Fcaslogin.jsp")!
    static let shiguangList = URL(string: "https://dekt.upc.edu.cn/actvMng/actvMngFront!jumpActvCampListPageForWeb.action?page=1&oper=1")!

    static func httpsHost(_ url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }

    static func displayAddress(_ url: URL) -> String? {
        url.host.map { url.scheme == "http" ? "http://\($0)" : $0 }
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
    static let portal = CampusReadSession(host: "service.upc.edu.cn")
    static let shiguang = CampusReadSession(host: "dekt.upc.edu.cn")

    let host: String
    @Published private(set) var generation = UUID()
    @Published private(set) var loggedIn = false
    private var cookies: [CampusSessionCookie] = []
    private var restored = false
    init(host: String) { self.host = host }
    static func clearSavedSessions() {
        portal.end()
        shiguang.end()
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
    var automaticallyVerify = false
    var skip: (() -> Void)? = nil
    var entryInstruction: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var store = CampusIdentity.website
    @State private var isBusinessPage = false
    @State private var address: String?
    @State private var message: String?
    @State private var loading = true
    @State private var reload = UUID()
    @State private var attempt: UUID?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let address { Text(address).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4) }
                if let entryInstruction, !isBusinessPage {
                    Text(entryInstruction).font(.footnote).foregroundStyle(.secondary).padding(8)
                }
                if let message { Text(message).font(.footnote).padding(8) }
                if loading { ProgressView("正在打开学校登录").padding(8) }
                CampusSchoolBrowser(
                    entry: entry, website: store,
                    onLoad: { url in
                        loading = false
                        address = CampusServiceEntry.displayAddress(url)
                        isBusinessPage = canVerifySession(at: url)
                    }, onError: { value in
                        loading = false
                        isBusinessPage = false
                        message = value
                    }, onFinish: { url in
                        if automaticallyVerify, attempt == nil, canVerifySession(at: url) {
                            attempt = UUID()
                        }
                    }
                ).id(reload)
            }
            .navigationTitle("学校登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(attempt == nil ? "完成登录" : "正在验证") { attempt = UUID() }
                        .disabled(!isBusinessPage || attempt != nil)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("重新加载", systemImage: "arrow.clockwise") {
                        message = nil
                        loading = true
                        isBusinessPage = false
                        address = nil
                        reload = UUID()
                    }.disabled(attempt != nil)
                }
                ToolbarItem(placement: .bottomBar) {
                    if let skip { Button("跳过此服务", action: skip) }
                }
            }
        }
        .task(id: attempt) {
            guard attempt != nil else { return }
            defer { if !Task.isCancelled { attempt = nil } }
            let values = await store.httpCookieStore.allCookies()
            do {
                guard isBusinessPage else { throw CampusOnlineFailure.login }
                try await session.signIn(with: values, store: store, verify: verify)
                dismiss()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func canVerifySession(at url: URL) -> Bool {
        if CampusServiceEntry.httpsHost(url) == session.host { return true }
        // Shiguang returns from CAS on HTTP; session verification still reads the HTTPS API.
        return session.host == CampusServiceEntry.shiguangList.host
            && url.scheme == "http"
            && url.host?.lowercased() == session.host
            && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 80)
    }
}

struct CampusSchoolPage: View {
    let entry: URL
    let title: String
    let item: String?
    let requiresWeChatAuthorization: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isolatedWebsite: WKWebsiteDataStore?
    @State private var loadID = UUID()
    @State private var status: String?
    @State private var address: String?
    @State private var loading = true
    @State private var copied = false
    @State private var showWeChatLink = false

    init(entry: URL, title: String, item: String? = nil, isolatesSession: Bool = false,
         requiresWeChatAuthorization: Bool = false) {
        self.entry = entry
        self.title = title
        self.item = item
        self.requiresWeChatAuthorization = requiresWeChatAuthorization
        _isolatedWebsite = State(initialValue: isolatesSession ? WKWebsiteDataStore.nonPersistent() : nil)
    }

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
                if showWeChatLink {
                    Text("若校方页面要求在微信内授权，可分享此入口到微信后打开。")
                        .font(.footnote).padding(.horizontal)
                    ShareLink(item: entry) { Label("分享校方充值链接", systemImage: "square.and.arrow.up") }
                        .padding(8)
                }
                if let address { Text(address).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4) }
                CampusSchoolBrowser(entry: entry, website: isolatedWebsite ?? CampusIdentity.website, onLoad: { url in
                    loading = false
                    status = nil
                    address = CampusServiceEntry.displayAddress(url)
                    showWeChatLink = false
                }, onError: { message in
                    loading = false
                    status = message
                }, onWeChatRequired: requiresWeChatAuthorization ? { showWeChatLink = true } : nil)
                .id(loadID)
            }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重试", systemImage: "arrow.clockwise") {
                        status = nil
                        address = nil
                        showWeChatLink = false
                        loading = true
                        loadID = UUID()
                    }
                }
            }
        }
    }
}

@MainActor
final class CampusWebPopupHost: UIView {
    let root: WKWebView
    private var pages: [WKWebView]
    private let content = UIView()
    private let closeButton = UIButton(type: .system)
    var didRestorePage: ((WKWebView) -> Void)?
    var activeWebView: WKWebView { pages.last ?? root }

    init(root: WKWebView) {
        self.root = root
        pages = [root]
        super.init(frame: .zero)
        closeButton.setTitle("关闭新窗口", for: .normal)
        closeButton.addTarget(self, action: #selector(closeActivePopup), for: .touchUpInside)
        closeButton.isHidden = true
        let layout = UIStackView(arrangedSubviews: [closeButton, content])
        layout.axis = .vertical
        fit(layout, in: self)
        fit(root, in: content)
    }

    required init?(coder: NSCoder) { return nil }

    func openPopup(configuration: WKWebViewConfiguration, from opener: WKWebView) -> WKWebView {
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = opener.navigationDelegate
        child.uiDelegate = opener.uiDelegate
        child.allowsBackForwardNavigationGestures = true
        activeWebView.isHidden = true
        pages.append(child)
        closeButton.isHidden = false
        fit(child, in: content)
        return child
    }

    func closePopup(_ webView: WKWebView) {
        guard let index = pages.firstIndex(where: { $0 === webView }), index > 0 else { return }
        let wasVisible = webView === activeWebView
        pages.remove(at: index)
        remove(webView)
        activeWebView.isHidden = false
        closeButton.isHidden = pages.count == 1
        if wasVisible { didRestorePage?(activeWebView) }
    }

    func dismissPopups() {
        let didRestorePage = self.didRestorePage
        self.didRestorePage = nil
        for webView in pages.dropFirst().reversed() { closePopup(webView) }
        self.didRestorePage = didRestorePage
    }

    func dismantle() {
        didRestorePage = nil
        for webView in pages { remove(webView) }
        pages.removeAll()
    }

    @objc private func closeActivePopup() { closePopup(activeWebView) }

    private func remove(_ webView: WKWebView) {
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    private func fit(_ view: UIView, in holder: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            view.topAnchor.constraint(equalTo: holder.topAnchor),
            view.bottomAnchor.constraint(equalTo: holder.bottomAnchor)
        ])
    }
}

struct CampusSchoolBrowser: UIViewRepresentable {
    let entry: URL
    let website: WKWebsiteDataStore
    let onLoad: (URL) -> Void
    let onError: (String) -> Void
    var onFinish: ((URL) -> Void)? = nil
    var onHTTPSFailure: ((String) -> Void)? = nil
    var onWeChatRequired: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> CampusWebPopupHost {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = website
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        let browser = CampusWebPopupHost(root: web)
        context.coordinator.browser = browser
        browser.didRestorePage = { [weak coordinator = context.coordinator] page in
            coordinator?.show(page)
        }
        web.load(URLRequest(url: entry, timeoutInterval: 24))
        return browser
    }
    func updateUIView(_ browser: CampusWebPopupHost, context: Context) { context.coordinator.owner = self }
    static func dismantleUIView(_ browser: CampusWebPopupHost, coordinator: Coordinator) { browser.dismantle() }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var owner: CampusSchoolBrowser
        weak var browser: CampusWebPopupHost?
        private var lastSchoolURL: [ObjectIdentifier: URL] = [:]
        private var neutralCodeAttempts = Set<String>()
        init(_ owner: CampusSchoolBrowser) { self.owner = owner }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            browser?.openPopup(configuration: configuration, from: webView)
        }
        func webViewDidClose(_ webView: WKWebView) { browser?.closePopup(webView) }
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            CampusServerTrust.complete(challenge, completionHandler)
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            rememberSchoolURL(webView)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url else {
                decisionHandler(.allow)
                return
            }
            if owner.onWeChatRequired == nil, CampusWeChatBypass.isOAuth(target) {
                if let retry = neutralCodeRetryURL(webView) {
                    decisionHandler(.cancel)
                    webView.load(URLRequest(url: retry, timeoutInterval: 24))
                    return
                }
                decisionHandler(.allow)
                return
            }
            if let host = target.host, CampusServerTrust.isUniversityHost(host) {
                lastSchoolURL[ObjectIdentifier(webView)] = target
            }
            decisionHandler(.allow)
        }

        func show(_ webView: WKWebView) {
            if let url = webView.url, browser?.activeWebView === webView { owner.onLoad(url) }
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if owner.onWeChatRequired == nil, let url = webView.url, CampusWeChatBypass.isOAuth(url) {
                if retryWithoutWeChat(webView) { return }
                owner.onError("学校网页要求微信授权，已尝试跳过但未成功。")
                return
            }
            rememberSchoolURL(webView)
            show(webView)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if owner.onWeChatRequired == nil, let url = webView.url, CampusWeChatBypass.isOAuth(url) {
                if retryWithoutWeChat(webView) { return }
                owner.onError("学校网页要求微信授权，已尝试跳过但未成功。")
                return
            }
            show(webView)
            guard let url = webView.url, browser?.activeWebView === webView else { return }
            owner.onFinish?(url)
            if CampusWeChatBypass.isOAuth(url), let required = owner.onWeChatRequired { required() }
            webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 600) : ''") { [weak self, weak webView] value, _ in
                guard let self, let webView else { return }
                Task { @MainActor in
                    guard self.browser?.activeWebView === webView, webView.url == url,
                          let text = value as? String else { return }
                    let weChatWall = CampusWeChatBypass.isWeChatWall(text)
                    if let required = self.owner.onWeChatRequired {
                        let invalidCode = text.localizedCaseInsensitiveContains("invalid code") && text.contains("40029")
                        if weChatWall || invalidCode { required() }
                    } else if weChatWall {
                        _ = self.retryWithoutWeChat(webView)
                    }
                }
            }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if browser?.activeWebView === webView { failed(error) }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if browser?.activeWebView === webView { failed(error) }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if browser?.activeWebView === webView { owner.onError("网页已关闭，请重试。") }
        }
        private func failed(_ error: Error) {
            let ns = error as NSError
            let host = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host ?? owner.entry.host ?? "学校网页"
            if ns.domain == NSURLErrorDomain && (-1204 ... -1200).contains(ns.code) {
                owner.onError("\(host) 的 HTTPS 连接或证书校验失败。")
                owner.onHTTPSFailure?(host)
            } else if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut {
                owner.onError("连接 \(host) 超时。")
            } else if ns.code != NSURLErrorCancelled && (ns.domain != "WebKitErrorDomain" || ns.code != 102) {
                owner.onError("无法连接到 \(host)，请检查网络后重试。")
            }
        }

        private func rememberSchoolURL(_ webView: WKWebView) {
            guard let url = webView.url, let host = url.host,
                  CampusServerTrust.isUniversityHost(host) else { return }
            lastSchoolURL[ObjectIdentifier(webView)] = url
        }

        private func neutralCodeRetryURL(_ webView: WKWebView) -> URL? {
            let source = lastSchoolURL[ObjectIdentifier(webView)] ?? owner.entry
            for code in CampusWeChatBypass.neutralCodes {
                guard let target = CampusWeChatBypass.retryURL(for: source, code: code),
                      neutralCodeAttempts.insert(target.absoluteString).inserted else { continue }
                return target
            }
            return nil
        }

        private func retryWithoutWeChat(_ webView: WKWebView) -> Bool {
            guard let target = neutralCodeRetryURL(webView) else { return false }
            webView.load(URLRequest(url: target, timeoutInterval: 24))
            return true
        }
    }
}
