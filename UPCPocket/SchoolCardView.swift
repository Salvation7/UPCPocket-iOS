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
    @State private var confirmCheckout = false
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
                            }, onPaymentOpened: { leftForPayment = true }) { token in
                sheet = nil
                store.login(token, section: section, month: monthly ? month : nil)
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
        .onDisappear {
            if section == .history { store.resetHistory() }
            else { store.cancel() }
        }
        .onChange(of: scenePhase) { _, new in
            if section == .recharge, leftForPayment, new == .active {
                leftForPayment = false
                store.checkOrder()
            }
        }
        .onChange(of: store.authenticated) { _, authenticated in
            if !authenticated, sheet == .recharge { sheet = nil }
        }
        .alert("充值到本人校园卡？", isPresented: $confirmCheckout) {
            Button("取消", role: .cancel) {}
            Button("前往学校收银台") {
                guard let url = URL(string: "weixin://"), UIApplication.shared.canOpenURL(url) else {
                    wechatMissing = true
                    return
                }
                store.checkout(amount: amount) { valid in checkoutAmount = valid; sheet = .recharge }
            }
        } message: {
            if let cents = store.rechargeRules?.amount(amount) {
                Text("已选 " + SchoolCardProtocol.money(cents) + "。在学校收银台核对收款卡号和实际金额后提交。")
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
                Button {
                    confirmCheckout = true
                } label: {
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

private struct CardPortalSheet: View {
    let mode: CardSheet
    let websiteData: WKWebsiteDataStore
    let amount: Int64?
    let onOrder: (URL) -> Bool
    let onPaymentOpened: () -> Void
    let onToken: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    @State private var diagnostic: String?
    @State private var loading = true
    @State private var host = SchoolCardProtocol.host
    @State private var readAttempt = 0
    @State private var notice: String?
    @State private var payment: (url: URL, schoolOrder: URL)?
    @State private var confirmPayment = false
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
                                error: $error, diagnostic: $diagnostic, notice: $notice, onToken: onToken) { url, order in
                        payment = (url, order)
                        confirmPayment = true
                    }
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
                    guard let handoff = payment, mode == .portal || onOrder(handoff.schoolOrder) else {
                        payment = nil
                        notice = "本次充值状态已改变，请关闭页面后核对订单。"
                        return
                    }
                    payment = nil
                    openURL(handoff.url) { accepted in
                        if accepted { onPaymentOpened() }
                        notice = accepted ? "请返回校方订单记录核对本次充值结果。" : "未能打开微信。请先查看校方订单状态。"
                    }
                }
            } message: { Text("请以学校和微信收银台显示的收款方及金额为准。") }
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
    let onToken: (String) -> Void
    let onPayment: (URL, URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteData
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = mode == .portal
        view.load(URLRequest(url: mode == .recharge ? SchoolCardProtocol.rechargePage : SchoolCardProtocol.entry, timeoutInterval: 30))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.openedCheckout != openCheckout {
            coordinator.openedCheckout = openCheckout
            view.load(URLRequest(url: SchoolCardProtocol.rechargePage))
        }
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
        var openedCheckout = 0
        var ended = false
        private var offeredPayment = false
        private var cashierOrder: URL?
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
            let result = try? await view.callAsyncJavaScript(script, arguments: ["value": value], in: nil, contentWorld: .defaultClient)
            if !ended {
                parent.notice = result as? Bool == true ? "金额已填入，请核对后在校方页面确认。" : "请在校方充值页面手动选择或输入已选金额。"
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
                let result = try? await view.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
                if !ended, view.url == url, let value = result as? String, let token = SchoolCardProtocol.token(value) {
                    ended = true
                    parent.onToken(token)
                    return
                }
                let cookies = await parent.websiteData.httpCookieStore.allCookies()
                let business = cookies.filter {
                    $0.name == "synjones-auth" && [SchoolCardProtocol.host, "." + SchoolCardProtocol.host]
                        .contains($0.domain.lowercased()) && ($0.expiresDate ?? .distantFuture) > Date()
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
            if (host == SchoolCardProtocol.host || CampusServiceEntry.signInHosts.contains(host)) { return true }
            return parent.mode != .login && SchoolCardProtocol.tenpay(url)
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
            guard !ended, let url = action.request.url else { decisionHandler(.cancel); return }
            let main = action.targetFrame?.isMainFrame == true
            if main, action.request.httpMethod == "GET", let secure = SchoolCardProtocol.secureLoginCallback(url),
               cashierOrder == nil {
                decisionHandler(.cancel)
                view.load(URLRequest(url: secure))
                return
            }
            if parent.mode != .login, (main || action.targetFrame == nil),
               action.sourceFrame.isMainFrame, let origin = action.sourceFrame.request.url, SchoolCardProtocol.tenpay(origin),
               SchoolCardProtocol.wechatPayment(url) {
                decisionHandler(.cancel)
                if !offeredPayment, let cashierOrder, parent.mode == .portal || parent.onOrder(cashierOrder) {
                    offeredPayment = true
                    parent.onPayment(url, cashierOrder)
                }
                return
            }
            if parent.mode != .login, main, action.request.httpMethod == "GET", url.scheme == "http",
               let secure = SchoolCardProtocol.securePaymentCallback(url) {
                decisionHandler(.cancel)
                view.load(URLRequest(url: secure))
                return
            }
            guard allowed(url) else {
                decisionHandler(.cancel)
                if main || action.targetFrame == nil {
                    report("该跳转超出校园卡服务范围。若已提交充值，请先核对订单状态。",
                           stage: "跳转 · 域名或协议不匹配", url: url, previous: view.url)
                }
                return
            }
            if parent.mode == .login, main, action.request.httpMethod == "GET", let token = SchoolCardProtocol.resultToken(url) {
                callbackToken = token
            }
            if parent.mode != .login, main || action.targetFrame == nil {
                if parent.mode == .recharge && !SchoolCardProtocol.checkoutPage(url) &&
                    !(cashierOrder == nil && SchoolCardProtocol.accountTransit(url)) {
                    decisionHandler(.cancel)
                    report("校方充值页重定向到了未识别的页面。若已提交充值，请先核对订单状态。",
                           stage: "跳转 · 充值路径不匹配", url: url, previous: view.url)
                    return
                }
                if SchoolCardProtocol.tenpay(url) {
                    let fromCashier = action.sourceFrame.request.url.map(SchoolCardProtocol.tenpay) == true
                    let fromCard = action.sourceFrame.request.url.flatMap(SchoolCardProtocol.secureHost) == SchoolCardProtocol.host
                    if let callback = SchoolCardProtocol.cashierOrder(url), fromCard,
                       parent.mode == .portal || parent.onOrder(callback) {
                        cashierOrder = callback
                    } else if cashierOrder == nil || !fromCashier ||
                        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "redirect_url" }) == true {
                        decisionHandler(.cancel)
                        report("无法核对收银台对应的校方订单。请先查询本次充值记录。",
                               stage: "跳转 · 无法关联收银台订单", url: url, previous: view.url)
                        return
                    }
                } else if parent.mode == .recharge, SchoolCardProtocol.orderID(url) != nil, !parent.onOrder(url) {
                    decisionHandler(.cancel)
                    report("该订单与本次充值不一致。请关闭页面后核对校方记录。",
                           stage: "跳转 · 回跳订单待核对", url: url, previous: view.url)
                    return
                }
            }
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                if action.request.httpMethod == "GET" || (cashierOrder != nil && SchoolCardProtocol.tenpay(url)) {
                    view.load(action.request)
                }
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame {
                guard let http = response.response as? HTTPURLResponse, let url = http.url else {
                    decisionHandler(.cancel)
                    report("学校页面未返回可显示的响应。", stage: "页面响应 · 格式未知", url: response.response.url, previous: view.url)
                    return
                }
                guard allowed(url), http.statusCode < 400,
                      parent.mode != .recharge || SchoolCardProtocol.checkoutPage(url) ||
                        (cashierOrder == nil && SchoolCardProtocol.accountTransit(url)) else {
                    decisionHandler(.cancel)
                    report("学校页面暂不可用。若已提交充值，请先核对订单状态。",
                           stage: "页面响应 · HTTP \(http.statusCode)", url: url, previous: view.url)
                    return
                }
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
            report("请检查校园网络连接后重试。若已提交充值，请先核对订单状态。",
                   stage: "网络加载失败 · \(ns.code)", url: nil)
        }
    }
}
