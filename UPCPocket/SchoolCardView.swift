import SwiftUI
import UIKit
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
    @State private var confirmClear = false
    @State private var wechatMissing = false
    @State private var leftForPayment = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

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
                        Button("退出校园卡账号", role: .destructive) { store.clearVerifiedSession() }
                    } else {
                        Button { sheet = .login } label: { Label("登录本人校园卡", systemImage: "person.crop.circle") }
                            .accessibilityIdentifier("school-card.open")
                            .disabled(store.busy)
                    }
                    Button {
                        checkoutAmount = nil
                        sheet = .portal
                    } label: { Label("打开校方校园卡页面", systemImage: "globe") }
                }
            Section {
                CampusBrowserLink(url: SchoolCardProtocol.guide) {
                    Label("校园卡使用指南与常见问题", systemImage: "questionmark.circle")
                }
            }
        }
        .navigationTitle(section.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet) { mode in
            CardPortalSheet(mode: mode, websiteData: store.websiteData, amount: checkoutAmount,
                            onOrder: { [checkout = store.pending?.attempt] url in
                                mode == .recharge && store.recordOrder(url, checkout: checkout)
                            }, onPaymentOpened: { leftForPayment = true }) { result in
                sheet = nil
                store.login(result, section: section, month: monthly ? month : nil)
            }
            .onDisappear { if mode == .recharge { store.checkOrder() } }
        }
        .onAppear {
            guard store.authenticated else {
                store.restore(section: section, month: monthly ? month : nil)
                return
            }
            if section == .history { store.history(month: monthly ? month : nil) }
            if section == .balance { store.refreshBalance() }
            if section == .recharge { store.prepareRecharge() }
        }
        .onDisappear { store.leave(section) }
        .onChange(of: scenePhase) { _, new in
            if section == .recharge, leftForPayment, new == .active {
                leftForPayment = false
                store.checkOrder()
            }
        }
        .onChange(of: store.authenticated) { _, authenticated in
            if !authenticated {
                if sheet == .recharge { sheet = nil }
                store.restore(section: section, month: monthly ? month : nil)
            }
        }
        .alert("未找到微信", isPresented: $wechatMissing) {
            Button("好", role: .cancel) {}
        } message: { Text("请在此设备安装微信后再发起充值。") }
        .alert("已核对本次充值？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("已核对，清除本机标记", role: .destructive) { store.clearAfterChecking() }
        } message: { Text("请先核对校方订单和微信账单，确认上一笔的结果后再发起充值。") }
    }

    private func openCheckout() {
        guard let url = URL(string: "weixin://"), UIApplication.shared.canOpenURL(url) else {
            wechatMissing = true
            return
        }
        store.checkout(amount: amount) { valid in
            checkoutAmount = valid
            sheet = .recharge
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
        if let rules = store.rechargeRules, store.authenticated, store.pending == nil {
            Section {
                let presets = SchoolCardProtocol.displayedRechargeAmounts(rules)
                if !presets.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 3)) {
                        ForEach(presets, id: \.self) { value in
                            let label = value.isMultiple(of: 100) ? "¥\(value / 100)" : SchoolCardProtocol.money(value)
                            Button {
                                amount = String(SchoolCardProtocol.money(value).dropFirst())
                            } label: {
                                Text(label).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                                    .frame(maxWidth: .infinity, minHeight: 32)
                            }.buttonStyle(.bordered)
                                .accessibilityAddTraits(rules.amount(amount) == value ? .isSelected : [])
                        }
                    }
                }
                if !rules.presetOnly {
                    TextField(rules.integerOnly ? "输入整数金额（元）" : "输入金额（元）", text: $amount)
                        .keyboardType(rules.integerOnly ? .numberPad : .decimalPad)
                }
                Button(action: openCheckout) {
                    let label = rules.amount(amount).map(SchoolCardProtocol.money) ?? ""
                    Label {
                        Text(label.isEmpty ? "前往校方确认充值" : "前往校方确认充值 " + label)
                    } icon: {
                        Image(systemName: "creditcard").frame(width: 22)
                    }
                }
                .disabled(store.busy || rules.amount(amount) == nil)
                .accessibilityIdentifier("school-card.recharge.open")
            } header: {
                Text("充值金额")
            } footer: {
                Text("可输入 \(SchoolCardProtocol.money(rules.minimum)) 至 \(SchoolCardProtocol.money(rules.maximum))。在校方页面核对卡片及金额，确认后前往微信付款。")
            }
        }
        if store.authenticated, store.pending == nil {
            Button("更新校方充值规则") { store.prepareRecharge() }.disabled(store.busy)
        }
        if let pending = store.pending {
            Section("本次充值") {
                LabeledContent("所选金额", value: SchoolCardProtocol.money(pending.amount))
                LabeledContent("发起时间") { Text(pending.started, format: .dateTime.month().day().hour().minute()) }
                if let order = pending.order { LabeledContent("校方订单号", value: order) }
                if let message = store.orderMessage { Text(message) }
                if pending.order != nil {
                    Button("查询校方订单状态") { store.checkOrder() }.disabled(store.busy)
                } else {
                    Text("请打开校方校园卡页面查看订单记录。").foregroundStyle(.secondary)
                }
                Button("核对后清除本次记录") { confirmClear = true }.disabled(store.busy)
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

struct SchoolCardAccountSignIn: View {
    let onLoginResult: (SchoolCardProtocol.LoginResult) -> Void

    var body: some View {
        CardPortalSheet(mode: .login, websiteData: SchoolCardStore.shared.websiteData, amount: nil,
                        onOrder: { _ in false }, onPaymentOpened: {}, onLoginResult: onLoginResult)
    }
}

@MainActor
enum SchoolCardWebSession {
    static func loginResult(in view: WKWebView, url: URL,
                            website: WKWebsiteDataStore) async -> SchoolCardProtocol.LoginResult? {
        if let result = SchoolCardProtocol.loginResult(url) { return result }
        guard SchoolCardProtocol.isResult(url), view.url == url else { return nil }

        let script = """
        (() => {
            if (location.origin !== 'https://mb-xyk.upc.edu.cn' ||
                !(location.pathname === '/plat' || location.pathname.startsWith('/plat/') ||
                  location.pathname.startsWith('/campus-card/'))) return null;
            return sessionStorage.getItem('synjones-auth') || localStorage.getItem('synjones-auth')
                || sessionStorage.getItem('access_token') || localStorage.getItem('access_token');
        })()
        """
        let result = try? await view.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
        guard view.url == url else { return nil }
        if let value = result as? String, let token = SchoolCardProtocol.token(value) { return .token(token) }

        let cookies = await website.httpCookieStore.allCookies()
        let business = cookies.filter {
            $0.name == "synjones-auth" && [SchoolCardProtocol.host, "." + SchoolCardProtocol.host]
                .contains($0.domain.lowercased()) && ($0.expiresDate ?? .distantFuture) > Date()
        }
        guard view.url == url, business.count == 1 else { return nil }
        return SchoolCardProtocol.token(business[0].value).map(SchoolCardProtocol.LoginResult.token)
    }
}

private struct CardPortalSheet: View {
    let mode: CardSheet
    let websiteData: WKWebsiteDataStore
    let amount: Int64?
    let onOrder: (URL) -> Bool
    let onPaymentOpened: () -> Void
    let onLoginResult: (SchoolCardProtocol.LoginResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var diagnostic: String?
    @State private var loading = true
    @State private var host = SchoolCardProtocol.host
    @State private var readAttempt = 0
    @State private var notice: String?
    @State private var payment: (url: URL, schoolOrder: URL)?
    @State private var openingPayment = false
    @State private var attemptedAutomaticPayment = false
    @State private var fillAttempt = 0
    @State private var openCheckout = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error {
                    ContentUnavailableView {
                        Label("校园卡页面未能打开", systemImage: "wifi.exclamationmark")
                    } description: {
                        VStack(spacing: 8) {
                            Text(error)
                            if let diagnostic {
                                Text(verbatim: diagnostic)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    } actions: {
                        if let diagnostic {
                            ShareLink(item: diagnostic) {
                                Label("分享跳转诊断", systemImage: "square.and.arrow.up")
                            }
                        }
                        if mode == .recharge {
                            Button("关闭并核对充值") { dismiss() }
                        } else {
                            Button("重新打开") {
                                self.error = nil
                                diagnostic = nil
                                loading = true
                                host = SchoolCardProtocol.host
                            }
                        }
                    }
                } else {
                    CardWebView(mode: mode, websiteData: websiteData, amount: amount, fillAttempt: fillAttempt, openCheckout: openCheckout,
                                onOrder: onOrder, readAttempt: readAttempt, host: $host, loading: $loading,
                                error: $error, diagnostic: $diagnostic, notice: $notice,
                                onLoginResult: onLoginResult, onPayment: receivePayment)
                    .overlay { if loading { ProgressView().padding().background(.regularMaterial, in: Capsule()).allowsHitTesting(false) } }
                }
                if mode == .recharge, let amount {
                    HStack {
                        Text("已选 " + SchoolCardProtocol.money(amount))
                        Spacer()
                        Menu("充值操作") {
                            Button("打开充值表单") { openCheckout += 1 }
                            Button("填入所选金额") { fillAttempt += 1 }
                        }
                            .disabled(error != nil || host != SchoolCardProtocol.host)
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if payment != nil, error == nil {
                    Button("进入微信付款", systemImage: "arrow.up.right.square", action: openPayment)
                        .campusActionStyle(prominent: true)
                        .padding(.vertical, 8)
                        .disabled(openingPayment)
                }
                if let notice { Text(notice).font(.footnote).padding(8) }
            }
            .navigationTitle(host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("school-card.web.close")
                }
                if mode == .login {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成登录") { readAttempt += 1 }
                            .disabled(error != nil || loading)
                    }
                }
            }
        }
    }

    private func receivePayment(_ handoff: (url: URL, schoolOrder: URL)?) {
        payment = handoff
        guard mode == .recharge, handoff != nil, !attemptedAutomaticPayment else { return }
        attemptedAutomaticPayment = true
        openPayment()
    }

    private func openPayment() {
        guard !openingPayment else { return }
        guard let handoff = payment, mode == .portal || onOrder(handoff.schoolOrder) else {
            payment = nil
            notice = "本次充值状态已改变，请关闭页面后核对订单。"
            return
        }
        openingPayment = true
        openURL(handoff.url) { accepted in
            openingPayment = false
            if accepted {
                payment = nil
                onPaymentOpened()
            }
            notice = accepted ? "请返回校方订单记录核对本次充值结果。" : "未能打开微信。请先查看校方订单状态。"
        }
    }
}

private struct CardWebView: UIViewRepresentable {
    let mode: CardSheet
    let websiteData: WKWebsiteDataStore
    let amount: Int64?
    let fillAttempt: Int
    let openCheckout: Int
    let onOrder: (URL) -> Bool
    let readAttempt: Int
    @Binding var host: String
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var diagnostic: String?
    @Binding var notice: String?
    let onLoginResult: (SchoolCardProtocol.LoginResult) -> Void
    let onPayment: ((url: URL, schoolOrder: URL)?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> CampusWebPopupHost {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteData
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        let browser = CampusWebPopupHost(root: view)
        context.coordinator.browser = browser
        browser.didRestorePage = { [weak coordinator = context.coordinator] page in
            coordinator?.show(page)
            coordinator?.continueCheckout(page)
        }
        view.load(URLRequest(url: mode == .recharge ? SchoolCardProtocol.rechargePage : SchoolCardProtocol.entry, timeoutInterval: 30))
        return browser
    }

    func updateUIView(_ browser: CampusWebPopupHost, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.openedCheckout != openCheckout {
            coordinator.openedCheckout = openCheckout
            coordinator.resetCheckoutNavigation()
            browser.dismissPopups()
            browser.root.load(URLRequest(url: SchoolCardProtocol.rechargePage))
        }
        let view = browser.activeWebView
        if coordinator.attempt != readAttempt {
            coordinator.attempt = readAttempt
            Task { @MainActor in await coordinator.finish(view, manual: true) }
        }
        if coordinator.fillAttempt != fillAttempt {
            coordinator.fillAttempt = fillAttempt
            Task { @MainActor in await coordinator.fillAmount(view) }
        }
    }

    static func dismantleUIView(_ browser: CampusWebPopupHost, coordinator: Coordinator) {
        coordinator.ended = true
        coordinator.resetCheckoutNavigation()
        browser.dismantle()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: CardWebView
        weak var browser: CampusWebPopupHost?
        var attempt = 0
        var fillAttempt = 0
        var openedCheckout = 0
        var ended = false
        private var cashierOrder: (entry: URL, order: URL)?
        private var checkoutTask: Task<Void, Never>?
        private var startedCheckoutLogin = false
        private var openedPortalRecharge = false
        private var autoFilledAmount = false
        init(parent: CardWebView) { self.parent = parent }

        func resetCheckoutNavigation() {
            checkoutTask?.cancel()
            startedCheckoutLogin = false
            openedPortalRecharge = false
            autoFilledAmount = false
        }

        func continueCheckout(_ view: WKWebView) {
            guard parent.mode == .recharge, !ended, !autoFilledAmount,
                  browser?.activeWebView === view,
                  view.url.map(SchoolCardProtocol.isResult) == true else { return }
            checkoutTask?.cancel()
            checkoutTask = Task { @MainActor [weak self, weak view] in
                // The mobile portal can mount and switch views without a new document load.
                for _ in 0..<40 {
                    guard !Task.isCancelled, let self, let view, !self.ended,
                          self.browser?.activeWebView === view,
                          view.url.map(SchoolCardProtocol.isResult) == true else { return }
                    if await self.advanceCheckout(view, automatically: true) { return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }

        func fillAmount(_ view: WKWebView) async {
            _ = await advanceCheckout(view, automatically: false)
        }

        private func advanceCheckout(_ view: WKWebView, automatically: Bool) async -> Bool {
            guard !Task.isCancelled, !ended, browser?.activeWebView === view,
                  parent.mode == .recharge, let amount = parent.amount,
                  let url = view.url, SchoolCardProtocol.isResult(url) else { return true }
            // The school page owns confirmation and order creation.
            let rechargeFormScript = #"""
            const page = new URL(location.href);
            const paths = ['/plat', '/campus-card'];
            if (page.origin !== 'https://mb-xyk.upc.edu.cn' || page.searchParams.has('ticket') ||
                !paths.some(path => page.pathname === path || page.pathname.startsWith(path + '/'))) return 'wait';

            const visible = element => element.getClientRects().length > 0;
            const text = element => (element.innerText || element.textContent || '').trim();
            const body = document.body?.innerText || '';
            if (page.pathname === '/plat/login' ||
                (body.includes('欢迎登录移动服务平台') && body.includes('统一身份认证'))) return 'login';

            const names = page.searchParams.getAll('name');
            const rechargeRoute = page.pathname === '/campus-card/cardRecharge' ||
                (['/campus-card', '/campus-card/', '/campus-card/index.html'].includes(page.pathname) &&
                 names.length === 1 && names[0] === 'cardRecharge');
            const rechargeForm = rechargeRoute || (body.includes('卡片充值') &&
                body.includes('充值金额') && body.includes('立即充值'));
            const fields = Array.from(document.querySelectorAll('input')).filter(e =>
                !e.disabled && !e.readOnly && visible(e) &&
                (e.type === 'number' || e.inputMode === 'decimal' || (e.placeholder || '').includes('金额')));
            if (!rechargeForm || fields.length !== 1) {
                if (openFromPortal && body.includes('账户余额') && body.includes('卡片充值')) {
                    const links = Array.from(document.querySelectorAll('a, button, [role="button"], div, span, p'))
                        .filter(e => e.children.length === 0 && visible(e) && text(e) === '卡片充值');
                    if (links.length === 1) {
                        links[0].click();
                        return 'opened';
                    }
                }
                return 'wait';
            }
            const field = fields[0];
            if (automatically && !/金额|amount|money/i.test(
                [field.placeholder, field.id, field.name, field.getAttribute('aria-label')].join(' '))) return 'wait';
            if (automatically && field.value.trim()) return 'existing';
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, value);
            field.dispatchEvent(new Event('input', {bubbles:true}));
            field.dispatchEvent(new Event('change', {bubbles:true}));
            return 'filled';
            """#
            let value = String(SchoolCardProtocol.money(amount).dropFirst())
            let result = try? await view.callAsyncJavaScript(rechargeFormScript, arguments: [
                "value": value, "automatically": automatically, "openFromPortal": automatically && !openedPortalRecharge
            ], in: nil, contentWorld: .defaultClient)
            guard !Task.isCancelled, !ended, browser?.activeWebView === view else { return true }
            switch (result as? String) ?? "" {
            case "login" where automatically:
                guard !startedCheckoutLogin, view.url == url else { return true }
                startedCheckoutLogin = true
                parent.loading = true
                view.load(URLRequest(url: SchoolCardProtocol.entry, timeoutInterval: 30))
                return true
            case "opened":
                openedPortalRecharge = true
            case "filled":
                autoFilledAmount = true
                parent.notice = "金额已填入，请在校方页面核对。"
                return true
            case "existing":
                autoFilledAmount = true
                return true
            default:
                if !automatically { parent.notice = "请在校方充值页面手动选择或输入已选金额。" }
            }
            return false
        }

        func finish(_ view: WKWebView, manual: Bool) async {
            guard !ended, parent.mode == .login, browser?.activeWebView === view else { return }
            if let url = view.url,
               let result = await SchoolCardWebSession.loginResult(in: view, url: url, website: parent.websiteData),
               browser?.activeWebView === view, view.url == url {
                completeLogin(result)
                return
            }
            if manual && !ended { parent.notice = "请先完成学校认证。如果网页已显示个人信息，可使用「打开校方校园卡页面」核对。" }
        }

        private func completeLogin(_ result: SchoolCardProtocol.LoginResult) {
            guard !ended, parent.websiteData === CampusIdentity.website else { return }
            ended = true
            parent.onLoginResult(result)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            browser?.openPopup(configuration: configuration, from: webView)
        }

        func webViewDidClose(_ webView: WKWebView) { browser?.closePopup(webView) }
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            CampusServerTrust.complete(challenge, completionHandler)
        }

        private func report(_ message: String, stage: String, url: URL?, previous: URL? = nil) {
            guard parent.error == nil else { return }
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
            let source = previous.flatMap(SchoolCardProtocol.navigationRoute)
            let destination = url.flatMap(SchoolCardProtocol.navigationRoute)
            parent.diagnostic = ["UPC Pocket · 构建 \(build)", stage,
                                 source.map { "来源 \($0)" },
                                 destination.map { "目标 \($0)" }].compactMap { $0 }.joined(separator: "\n")
            parent.loading = false
            parent.error = message
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let request = request(from: action, getter: #selector(getter: WKNavigationAction.request)),
                  let url = request.url else {
                decisionHandler(.allow)
                return
            }
            let main = action.targetFrame?.isMainFrame == true
            let topLevel = main || action.targetFrame == nil
            let origin = action.sourceFrame.securityOrigin
            let sourceURL = self.request(from: action.sourceFrame, getter: #selector(getter: WKFrameInfo.request))?.url
            let sourceHost = origin.protocol == "https" && (origin.port == 0 || origin.port == 443)
                ? origin.host.lowercased() : sourceURL.flatMap(SchoolCardProtocol.secureHost)
            let fromCashier = sourceHost == SchoolCardProtocol.cashierHost
            if parent.mode == .login, topLevel, browser?.activeWebView === view {
                let isGET = request.httpMethod == "GET"
                if isGET, let secureURL = SchoolCardProtocol.secureCASCallback(url) {
                    decisionHandler(.cancel)
                    view.load(URLRequest(url: secureURL, timeoutInterval: 30))
                    return
                }
                if url.scheme?.lowercased() == "http" {
                    decisionHandler(.cancel)
                    report("登录跳转未能建立安全连接，请重新打开校园卡登录。", stage: "HTTP 登录跳转", url: url)
                    return
                }
                if isGET, let result = SchoolCardProtocol.loginResult(url) {
                    // Stop before the school frontend can consume the same one-time ticket.
                    decisionHandler(.cancel)
                    Task { @MainActor [weak self] in self?.completeLogin(result) }
                    return
                }
            }
            if url.scheme?.lowercased() == "weixin" {
                decisionHandler(.cancel)
                guard !ended, parent.mode != .login, topLevel, action.sourceFrame.isMainFrame,
                      browser?.activeWebView === view else { return }
                if fromCashier, SchoolCardProtocol.wechatPayment(url), let cashierOrder,
                   parent.mode == .portal || parent.onOrder(cashierOrder.order) {
                    parent.onPayment((url, cashierOrder.order))
                } else {
                    parent.notice = "未能关联可用的微信付款链接。请在校方页面核对订单。"
                }
                return
            }
            if !ended, parent.mode != .login, topLevel, browser?.activeWebView === view {
                if SchoolCardProtocol.secureHost(url) == SchoolCardProtocol.cashierHost {
                    if sourceHost == SchoolCardProtocol.host, let order = SchoolCardProtocol.cashierOrder(url),
                       parent.mode == .portal || parent.onOrder(order) {
                        cashierOrder = (url, order)
                    } else if cashierOrder?.entry != url &&
                        (!fromCashier || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "redirect_url" }) == true) {
                        cashierOrder = nil
                        parent.onPayment(nil)
                    }
                } else if url.scheme == "http" || url.scheme == "https" {
                    cashierOrder = nil
                    parent.onPayment(nil)
                    if parent.mode == .recharge, SchoolCardProtocol.orderID(url) != nil, !parent.onOrder(url) {
                        parent.notice = "该订单未能关联到本次充值。请在校方页面核对订单。"
                    }
                }
            }
            decisionHandler(.allow)
        }

        private func request(from object: NSObject?, getter: Selector) -> NSURLRequest? {
            // Older WebKit can return nil even though the Swift request property is nonoptional.
            object?.perform(getter)?.takeUnretainedValue() as? NSURLRequest
        }

        func show(_ view: WKWebView) {
            guard browser?.activeWebView === view, let url = view.url else { return }
            parent.host = CampusServiceEntry.displayAddress(url) ?? "校园卡"
            parent.loading = false
        }

        func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) { show(view) }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            if parent.mode == .recharge {
                continueCheckout(view)
                return
            }
            Task { @MainActor in
                await finish(view, manual: false)
            }
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if browser?.activeWebView === view { failed(error) }
        }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if browser?.activeWebView === view { failed(error) }
        }
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
            if browser?.activeWebView === view { parent.error = "校园卡网页已关闭，请重新打开。" }
        }

        private func failed(_ error: Error) {
            let ns = error as NSError
            if ended || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
                || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
            report("请检查校园网络连接后重试。若已提交充值，请先核对订单状态。",
                   stage: "网络加载失败 · \(ns.code)", url: ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
        }
    }
}
