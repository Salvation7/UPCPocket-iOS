import SwiftUI
import WebKit

enum SchoolCardSection: String, Identifiable {
    case balance = "校园卡余额"
    case history = "校园卡流水"
    case recharge = "校园卡充值"

    var id: Self { self }
}

private enum CardSheet: Int, Identifiable {
    case login, portal, recharge

    var id: Self { self }
}

struct SchoolCardView: View {
    var section: SchoolCardSection = .balance
    @ObservedObject private var store = SchoolCardStore.shared
    @State private var sheet: CardSheet?
    @State private var monthly = false
    @State private var month = Date()
    @State private var search = ""
    @State private var amount = ""
    @State private var checkoutAmount: Int64?
    @Environment(\.scenePhase) private var scenePhase

    init(section: SchoolCardSection = .balance) { self.section = section }

    var body: some View {
        List {
            switch section {
            case .balance: balanceSection
            case .history: historySection
            case .recharge: rechargeSection
            }
                if store.busy { ProgressView("正在查询校园卡") }
                if let message = store.message { Text(message).foregroundStyle(.secondary) }
                Section {
                    if store.authenticated {
                        Button("退出校园卡账号", role: .destructive) { store.logout() }
                    } else {
                        Button { store.logout(); sheet = .login } label: { Label("登录本人校园卡", systemImage: "person.crop.circle") }
                            .accessibilityIdentifier("school-card.open")
                            .disabled(store.busy)
                    }
                    Button {
                        checkoutAmount = nil
                        sheet = section == .recharge ? .recharge : .portal
                    } label: { Label("打开校方校园卡页面", systemImage: "globe") }
                }
            Section {
                Link(destination: SchoolCardProtocol.guide) {
                    Label("校园卡使用指南与常见问题", systemImage: "questionmark.circle")
                }
            }
        }
        .navigationTitle(section.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet) { mode in
            CardPortalSheet(mode: mode, websiteData: store.websiteData, amount: checkoutAmount,
                            onOrder: { [checkout = store.checkoutID] url in
                                if checkoutAmount != nil { store.recordOrder(url, checkout: checkout) }
                            }) { token in
                sheet = nil
                store.login(token, section: section, month: monthly ? month : nil)
            }
            .onDisappear { if mode == .recharge { store.checkOrder() } }
        }
        .onAppear {
            guard store.authenticated else { return }
            if section == .history { store.history(month: monthly ? month : nil) }
            if section == .balance { store.refreshBalance() }
            if section == .recharge { store.prepareRecharge() }
        }
        .onDisappear {
            if section == .history { store.resetHistory() }
            else { store.cancel() }
        }
        .onChange(of: scenePhase) { old, new in
            if section == .recharge, old == .background, new == .active { store.checkOrder() }
        }
    }

    @ViewBuilder private var balanceSection: some View {
        Section {
            if let balance = store.balance {
                LabeledContent("总余额", value: SchoolCardProtocol.money(balance.total))
                    .font(.title3.weight(.semibold))
                LabeledContent("卡内余额", value: SchoolCardProtocol.money(balance.settled))
                LabeledContent("过渡余额", value: SchoolCardProtocol.money(balance.pending))
            }
            if store.authenticated {
                Button("刷新余额") { store.refreshBalance() }.disabled(store.busy)
            } else { Text("登录学校账号后查看本人余额。").foregroundStyle(.secondary) }
        } header: { Text("本人校园卡") }
        Section {
            NavigationLink { SchoolCardView(section: .history) } label: { Label("消费流水", systemImage: "list.bullet.rectangle") }
            NavigationLink { SchoolCardView(section: .recharge) } label: { Label("校园卡充值", systemImage: "plus.circle") }
        }
    }

    private var shownRows: [SchoolCardTransaction] {
        if search.isEmpty { return store.rows }
        return store.rows.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.time.contains(search)
                || SchoolCardProtocol.money($0.amount).contains(search)
        }
    }

    @ViewBuilder private var rechargeSection: some View {
        if let rules = store.rechargeRules, store.authenticated {
            Section {
                if !rules.presets.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))]) {
                        ForEach(rules.presets, id: \.self) { value in
                            Button(SchoolCardProtocol.money(value)) {
                                amount = String(SchoolCardProtocol.money(value).dropFirst())
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if !rules.presetOnly {
                    TextField(rules.integerOnly ? "输入整数金额（元）" : "输入金额（元）", text: $amount)
                        .keyboardType(rules.integerOnly ? .numberPad : .decimalPad)
                }
                Button {
                    store.checkout(amount: amount) { valid in checkoutAmount = valid; sheet = .recharge }
                } label: {
                    let label = rules.amount(amount).map(SchoolCardProtocol.money) ?? ""
                    Label("前往校方确认充值 " + label, systemImage: "creditcard")
                }
                .disabled(store.busy || rules.amount(amount) == nil)
                .accessibilityIdentifier("school-card.recharge.open")
            } header: {
                Text("充值金额")
            } footer: {
                Text("可输入 \(SchoolCardProtocol.money(rules.minimum)) 至 \(SchoolCardProtocol.money(rules.maximum))。在校方页面核对卡片及金额，确认后前往微信付款。")
            }
        }
        if store.authenticated {
            Button("更新校方充值规则") { store.prepareRecharge() }.disabled(store.busy)
        }
        if store.hasOrder {
            Section("本次订单") {
                if let message = store.orderMessage { Text(message) }
                Button("查询校方订单状态") { store.checkOrder() }.disabled(store.busy)
            }
        }
    }

    @ViewBuilder private var historySection: some View {
        Section {
            Toggle("按月查询", isOn: $monthly)
            if monthly {
                DatePicker("选择月份（任意一天）", selection: $month, displayedComponents: .date)
            }
            if store.authenticated {
                Button("刷新流水") { store.history(month: monthly ? month : nil) }.disabled(store.busy)
            }
        }
        .onChange(of: monthly) { _, _ in store.history(month: monthly ? month : nil) }
        .onChange(of: month) { _, _ in if monthly { store.history(month: month) } }
        if let totals = store.totals {
            Section("收支汇总") {
                LabeledContent("收入", value: SchoolCardProtocol.money(totals.income))
                LabeledContent("支出", value: SchoolCardProtocol.money(totals.expenses))
            }
        }
        if let total = store.total {
            Section("已加载 \(store.rows.count) / \(total) 笔") {
                if total > 0 { TextField("搜索已加载的交易", text: $search) }
                if shownRows.isEmpty { Text(total == 0 ? "该时段没有流水。" : "已加载的流水中没有匹配项。").foregroundStyle(.secondary) }
                ForEach(shownRows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.title)
                            Spacer()
                            Text((row.amount > 0 ? "+" : "") + SchoolCardProtocol.money(row.amount))
                                .monospacedDigit()
                        }
                        Text(row.time).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if store.hasMore {
                    Button("加载更多") { store.more() }.disabled(store.busy)
                    Button("连续加载（最多 20 页）") { store.more(all: true) }.disabled(store.busy)
                }
            }
        }
    }
}

private struct CardPortalSheet: View {
    let mode: CardSheet
    let websiteData: WKWebsiteDataStore
    let amount: Int64?
    let onOrder: (URL) -> Void
    let onToken: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var loading = true
    @State private var host = SchoolCardProtocol.host
    @State private var readAttempt = 0
    @State private var notice: String?
    @State private var payment: URL?
    @State private var confirmPayment = false
    @State private var fillAttempt = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    ContentUnavailableView {
                        Label("校园卡页面未能打开", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("重新打开") { self.error = nil; loading = true; host = SchoolCardProtocol.host }
                    }
                } else {
                    CardWebView(mode: mode, websiteData: websiteData, amount: amount, fillAttempt: fillAttempt,
                                onOrder: onOrder, readAttempt: readAttempt, host: $host, loading: $loading,
                                error: $error, notice: $notice, onToken: onToken) { url in
                        payment = url
                        confirmPayment = true
                    }
                    .overlay { if loading { ProgressView().padding().background(.regularMaterial, in: Capsule()).allowsHitTesting(false) } }
                }
                if mode == .recharge, let amount {
                    HStack {
                        Text("已选 " + SchoolCardProtocol.money(amount))
                        Spacer()
                        Button("填入校方充值页") { fillAttempt += 1 }
                            .disabled(host != SchoolCardProtocol.host)
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if let notice { Text(notice).font(.footnote).padding(8) }
            }
            .navigationTitle(host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if mode == .login {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成登录") { readAttempt += 1 }
                            .disabled(error != nil || host != SchoolCardProtocol.host)
                    }
                }
            }
            .alert("前往微信确认付款？", isPresented: $confirmPayment) {
                Button("取消", role: .cancel) { payment = nil }
                Button("打开微信") {
                    guard let url = payment else { return }
                    payment = nil
                    openURL(url) { accepted in
                        notice = accepted ? "请返回校方订单记录核对本次充值结果。" : "未能打开微信。请先查看校方订单状态。"
                    }
                }
            }
        }
    }
}

private struct CardWebView: UIViewRepresentable {
    let mode: CardSheet
    let websiteData: WKWebsiteDataStore
    let amount: Int64?
    let fillAttempt: Int
    let onOrder: (URL) -> Void
    let readAttempt: Int
    @Binding var host: String
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var notice: String?
    let onToken: (String) -> Void
    let onPayment: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteData
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = mode != .login
        view.load(URLRequest(url: SchoolCardProtocol.entry, timeoutInterval: 30))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.attempt != readAttempt {
            coordinator.attempt = readAttempt
            Task { @MainActor in await coordinator.finish(view, manual: true) }
        }
        if coordinator.fillAttempt != fillAttempt {
            coordinator.fillAttempt = fillAttempt
            Task { @MainActor in await coordinator.fillAmount(view) }
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.ended = true
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: CardWebView
        var attempt = 0
        var fillAttempt = 0
        var ended = false
        private var pendingPayment: URL?
        private var callbackToken: String?
        init(parent: CardWebView) { self.parent = parent }

        func fillAmount(_ view: WKWebView) async {
            guard !ended, parent.mode == .recharge, let amount = parent.amount else { return }
            // Only edit an unambiguous visible amount field, after an explicit tap.
            // The school page owns its confirmation, order creation and payment.
            let script = """
            if (location.origin !== 'https://mb-xyk.upc.edu.cn' ||
                !location.pathname.startsWith('/campus-card/') ||
                new URL(location.href).searchParams.get('name') !== 'cardRecharge') return false;
            const fields = Array.from(document.querySelectorAll('input')).filter(e =>
                !e.disabled && !e.readOnly && e.getClientRects().length > 0 &&
                (e.type === 'number' || e.inputMode === 'decimal' || (e.placeholder || '').includes('金额')));
            if (fields.length !== 1) return false;
            fields[0].value = value;
            fields[0].dispatchEvent(new Event('input', {bubbles:true}));
            fields[0].dispatchEvent(new Event('change', {bubbles:true}));
            return true;
            """
            let value = String(SchoolCardProtocol.money(amount).dropFirst())
            let result = try? await view.callAsyncJavaScript(script, arguments: ["value": value], in: nil, in: .defaultClient)
            if !ended {
                parent.notice = result as? Bool == true ? "金额已填入，请核对后在校方页面确认。" : "请在校方首页打开校园卡充值，手动选择或输入已选金额。"
            }
        }

        func finish(_ view: WKWebView, manual: Bool) async {
            guard !ended, parent.mode == .login else { return }
            if let url = view.url, SchoolCardProtocol.isResult(url) {
                if let token = callbackToken {
                    ended = true
                    parent.onToken(token)
                    return
                }
                // The school page completes any ticket exchange. Read only the named
                // business token at its HTTPS origin, never CAS inputs or unrelated keys.
                let script = """
                (() => {
                    if (location.origin !== 'https://mb-xyk.upc.edu.cn' ||
                        !(location.pathname === '/plat' || location.pathname.startsWith('/plat/') ||
                          location.pathname.startsWith('/campus-card/'))) return null;
                    return sessionStorage.getItem('synjones-auth') || localStorage.getItem('synjones-auth')
                        || sessionStorage.getItem('access_token') || localStorage.getItem('access_token');
                })()
                """
                let result = try? await view.evaluateJavaScript(script, in: nil, in: .defaultClient)
                if !ended, view.url == url, let value = result as? String, let token = SchoolCardProtocol.token(value) {
                    ended = true
                    parent.onToken(token)
                    return
                }
                let cookies = await parent.websiteData.httpCookieStore.allCookies()
                let business = cookies.filter {
                    $0.name == "synjones-auth" && [$0.domain.lowercased(), "." + SchoolCardProtocol.host]
                        .contains(SchoolCardProtocol.host) && ($0.expiresDate ?? .distantFuture) > Date()
                }
                if !ended, view.url == url, business.count == 1, let token = SchoolCardProtocol.token(business[0].value) {
                    ended = true
                    parent.onToken(token)
                    return
                }
            }
            if manual && !ended { parent.notice = "请先完成学校认证。如果网页已显示个人信息，可使用「打开校方校园卡页面」核对。" }
        }

        private func allowed(_ url: URL) -> Bool {
            guard let host = SchoolCardProtocol.secureHost(url) else { return false }
            if [SchoolCardProtocol.host, "cas.upc.edu.cn", "i.upc.edu.cn"].contains(host) { return true }
            return parent.mode == .recharge && isTenpay(url)
        }

        private func isTenpay(_ url: URL) -> Bool {
            SchoolCardProtocol.secureHost(url) == "wx.tenpay.com" && url.path == "/cgi-bin/mmpayweb-bin/checkmweb"
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard !ended, let url = action.request.url else { decisionHandler(.cancel); return }
            let main = action.targetFrame?.isMainFrame == true
            if main, action.request.httpMethod == "GET", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
               parts.scheme == "http", parts.host?.lowercased() == SchoolCardProtocol.host, parts.user == nil,
               parts.password == nil, parts.port == nil || parts.port == 80,
               parts.percentEncodedPath == "/berserker-auth/cas/login/wislearn" {
                decisionHandler(.cancel)
                parts.scheme = "https"
                parts.port = nil
                if let secure = parts.url { view.load(URLRequest(url: secure)) }
                return
            }
            if parent.mode == .recharge, (main || action.targetFrame == nil),
               action.sourceFrame.isMainFrame, let origin = action.sourceFrame.request.url, isTenpay(origin),
               url.scheme == "weixin", url.host == "wap", url.path == "/pay", url.user == nil, url.password == nil,
               url.port == nil, url.fragment == nil, let query = url.query, !query.isEmpty {
                decisionHandler(.cancel)
                if pendingPayment != url {
                    pendingPayment = url
                    parent.onPayment(url)
                }
                return
            }
            guard allowed(url) else {
                decisionHandler(.cancel)
                if main { parent.error = "该跳转超出校园卡服务范围。若已提交充值，请先核对订单状态。" }
                return
            }
            if parent.mode == .login, main, action.request.httpMethod == "GET", let token = SchoolCardProtocol.resultToken(url) {
                callbackToken = token
            }
            if parent.mode == .recharge, main, SchoolCardProtocol.orderID(url) != nil {
                parent.onOrder(url)
            }
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                if action.request.httpMethod == "GET" { view.load(action.request) }
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame {
                guard let http = response.response as? HTTPURLResponse, let url = http.url, allowed(url), http.statusCode < 400
                else { decisionHandler(.cancel); parent.error = "学校页面暂不可用，请检查校园网络后重试。"; return }
            }
            decisionHandler(.allow)
        }

        func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
            if let host = view.url?.host { parent.host = host }
            parent.loading = false
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in await finish(view, manual: false) }
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { parent.error = "校园卡网页已关闭，请重新打开。" }

        private func failed(_ error: Error) {
            let ns = error as NSError
            if ended || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
                || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
            parent.error = "请检查校园网络连接后重试。若已提交充值，请先核对订单状态。"
        }
    }
}
