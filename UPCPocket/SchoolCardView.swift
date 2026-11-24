import SwiftUI
import WebKit

struct SchoolCardView: View {
    @State private var showsPortal = false

    var body: some View {
        List {
            Section {
                Button {
                    showsPortal = true
                } label: {
                    Label("打开校园卡服务", systemImage: "creditcard")
                }
                .accessibilityIdentifier("school-card.open")
            } header: {
                Text("本人余额")
            } footer: {
                Text("使用本人的学校账号登录，在校园卡页面查看余额。")
            }

            Section {
                Link(destination: SchoolCardPortal.guide) {
                    Label("校园卡使用指南与常见问题", systemImage: "questionmark.circle")
                }
            }
        }
        .navigationTitle("校园卡余额")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsPortal) {
            SchoolCardPortalSheet()
        }
    }
}

private enum SchoolCardPortal {
    static let host = "mb-xyk.upc.edu.cn"
    static let entry = URL(string: "https://mb-xyk.upc.edu.cn/berserker-auth/cas/redirect/wislearn?targetUrl=https%3A%2F%2Fmb-xyk.upc.edu.cn%2Fplat%2F%3Fname%3DloginTransit")!
    static let guide = URL(string: "https://nic.upc.edu.cn/7489/list.htm")!

    static func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased()
        else { return false }
        return [Self.host, "cas.upc.edu.cn", "i.upc.edu.cn"].contains(host)
    }

    // Some CAS deployments generate this callback with an HTTP scheme.
    // Preserve the encoded ticket and navigate only to its HTTPS equivalent.
    @MainActor static func secureCallback(for action: WKNavigationAction) -> URL? {
        guard action.targetFrame?.isMainFrame == true, action.request.httpMethod == "GET",
              let url = action.request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host?.lowercased() == host,
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 80,
              parts.percentEncodedPath == "/berserker-auth/cas/login/wislearn"
        else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
    }
}

private struct SchoolCardPortalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false
    @State private var loading = true
    @State private var host = SchoolCardPortal.host

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    ContentUnavailableView {
                        Label("校园卡页面未能打开", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("请检查校园网络连接后重试。")
                    } actions: {
                        Button("重新打开") {
                            host = SchoolCardPortal.host
                            loading = true
                            failed = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    SchoolCardWebView(host: $host, loading: $loading, failed: $failed)
                        .overlay {
                            if loading {
                                ProgressView("正在连接校园卡服务")
                                    .padding()
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            .navigationTitle(host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct SchoolCardWebView: UIViewRepresentable {
    @Binding var host: String
    @Binding var loading: Bool
    @Binding var failed: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: SchoolCardPortal.entry, timeoutInterval: 30))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: SchoolCardWebView

        init(parent: SchoolCardWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if let callback = SchoolCardPortal.secureCallback(for: action) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: callback))
                return
            }
            guard let url = action.request.url, SchoolCardPortal.accepts(url) else {
                decisionHandler(.cancel)
                if action.targetFrame?.isMainFrame == true { parent.failed = true }
                return
            }
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                if action.request.httpMethod == "GET" { webView.load(action.request) }
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame {
                guard let http = response.response as? HTTPURLResponse,
                      let url = http.url, SchoolCardPortal.accepts(url), http.statusCode < 400
                else {
                    decisionHandler(.cancel)
                    parent.failed = true
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let host = webView.url?.host { parent.host = host }
            parent.loading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            handle(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handle(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.failed = true
        }

        private func handle(_ error: Error) {
            let error = error as NSError
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            // WebKit may report a cancelled policy decision as a provisional failure.
            if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
            parent.failed = true
        }
    }
}
