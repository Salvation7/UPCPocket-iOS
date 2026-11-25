import SwiftUI
import SafariServices
import WebKit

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
    case login, changed, unavailable
    var errorDescription: String? {
        switch self {
        case .login: return "请登录学校服务后重新读取。"
        case .changed: return "学校返回的数据格式有变化，请刷新或使用学校页面核对。"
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

@MainActor
final class CampusReadSession: ObservableObject {
    let host: String
    @Published private(set) var generation = UUID()
    @Published private(set) var loggedIn = false
    private var cookies: [HTTPCookie] = []
    init(host: String) { self.host = host }

    func end() {
        cookies = []
        loggedIn = false
        generation = UUID()
    }
    func signIn(with values: [HTTPCookie], store: WKWebsiteDataStore,
                verify: @MainActor (CampusReadSession) async throws -> Void) async throws {
        let initial = generation
        let usable = values.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return (host == domain || (domain == "upc.edu.cn" && cookie.domain.hasPrefix("."))) &&
                (cookie.expiresDate ?? .distantFuture) > Date()
        }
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
        let matches = cookies.filter { cookie in
            (path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")) &&
                (cookie.expiresDate ?? .distantFuture) > Date()
        }
        if !matches.isEmpty { request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: matches) }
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
    @State private var attempt: UUID?
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let message { Text(message).font(.footnote).padding(8) }
                LoginBrowser(entry: entry, host: session.host, store: store, currentHost: $currentHost, message: $message)
            }
            .navigationTitle(currentHost.isEmpty ? "学校登录" : currentHost)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(attempt == nil ? "完成登录" : "正在验证") { attempt = UUID() }
                        .disabled(currentHost != session.host || attempt != nil)
                }
            }
        }
        .task(id: attempt) {
            guard attempt != nil else { return }
            defer { if !Task.isCancelled { attempt = nil } }
            let values: [HTTPCookie] = await withCheckedContinuation { continuation in
                store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            do {
                guard currentHost == session.host else { throw CampusOnlineFailure.login }
                try await session.signIn(with: values, store: store, verify: verify)
                dismiss()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
    private struct LoginBrowser: UIViewRepresentable {
        let entry: URL
        let host: String
        let store: WKWebsiteDataStore
        @Binding var currentHost: String
        @Binding var message: String?
        func makeCoordinator() -> Coordinator { Coordinator(self) }
        func makeUIView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = context.coordinator
            web.load(URLRequest(url: entry))
            return web
        }
        func updateUIView(_ web: WKWebView, context: Context) {}
        static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) { web.navigationDelegate = nil; web.stopLoading() }
        final class Coordinator: NSObject, WKNavigationDelegate {
            let owner: LoginBrowser
            init(_ owner: LoginBrowser) { self.owner = owner }
            func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                         decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
                guard let url = action.request.url, url.scheme == "https", url.user == nil, url.password == nil,
                      url.port == nil || url.port == 443,
                      [owner.host, "cas.upc.edu.cn", "i.upc.edu.cn"].contains(url.host ?? "") else {
                    decisionHandler(.cancel); return
                }
                decisionHandler(.allow)
            }
            func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { owner.currentHost = "" }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { owner.currentHost = webView.url?.host ?? "" }
            func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
                if (error as NSError).code != NSURLErrorCancelled { owner.message = CampusOnlineFailure.unavailable.localizedDescription }
            }
        }
    }
}
