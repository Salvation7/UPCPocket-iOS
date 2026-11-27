import SwiftUI
import WebKit

private struct ElectricityReading: Codable {
    let room: String
    let building: String
    let amount: String
    let date: Date
}

private let tangdaowanPowerPage = URL(string: "http://dfcz.upc.edu.cn/ShiYou/Default.aspx")!

struct NativePowerView: View {
    @AppStorage("pocket.preferredCampus") private var preferred = "唐岛湾"
    @AppStorage("power.lastReading") private var stored = Data()
    @State private var campus = ""
    @State private var connect = false
    var body: some View {
        List {
            Picker("校区", selection: $campus) {
                Text("唐岛湾").tag("唐岛湾"); Text("古镇口").tag("古镇口")
            }.pickerStyle(.segmented)
            if campus == "古镇口" {
                CampusBrowserLink(url: URL(string:"https://gzkdf.upc.edu.cn/acmswx/index.aspx")!) {
                    Label("查询古镇口电费", systemImage:"bolt")
                }
            } else {
                Button { connect = true } label: { Label("查询我的宿舍电量", systemImage:"bolt") }
                Text("唐岛湾电费系统使用 HTTP。请在学校页面完成所需微信授权，仅查询自己的宿舍。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let saved = try? JSONDecoder().decode(ElectricityReading.self, from: stored) {
                    Section("上次查询") {
                        Text("\(saved.building) · \(saved.room)")
                        LabeledContent("剩余电量", value: saved.amount)
                        Text(saved.date.formatted()).font(.footnote)
                        Button("清除记录", role: .destructive) { stored = Data(); PocketWidgetBridge.publishPower(amount: nil) }
                    }
                }
            }
        }.navigationTitle("宿舍电费")
        .onAppear {
            if campus.isEmpty { campus = preferred == "古镇口" ? preferred : "唐岛湾" }
            if let saved = try? JSONDecoder().decode(ElectricityReading.self, from: stored) {
                PocketWidgetBridge.publishPower(amount: saved.amount, updatedAt: saved.date)
            }
        }
        .sheet(isPresented: $connect) {
            PowerQuerySheet { value in if let data = try? JSONEncoder().encode(value) { stored = data; PocketWidgetBridge.publishPower(amount: value.amount, updatedAt: value.date) } }
        }
    }
}

private struct PowerQuerySheet: View {
    let onRead: (ElectricityReading) -> Void
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    @StateObject private var model = PowerMeter()
    @State private var room = ""
    @State private var building = ""
    @State private var copied = false
    @State private var wechatUnavailable = false
    var body: some View {
        NavigationStack {
            VStack {
                if model.buildings.isEmpty || model.requiresSchoolUI {
                    if let error = model.message { Text(error).font(.footnote).padding(.horizontal) }
                    if model.wechatRequired {
                        List {
                            Section("学校要求在微信内查询") {
                                Text("把学校链接发给微信「文件传输助手」，再在微信里点开链接，选择自己的楼栋和房号。")
                                ShareLink(item: tangdaowanPowerPage) {
                                    Label("分享学校电费查询链接", systemImage: "square.and.arrow.up")
                                }
                                Button("复制查询链接并打开微信") {
                                    UIPasteboard.general.url = tangdaowanPowerPage
                                    copied = true
                                    if let url = URL(string: "weixin://") { openURL(url) { wechatUnavailable = !$0 } }
                                }
                                if copied { Text(wechatUnavailable ? "链接已复制。请手动打开微信。" : "链接已复制，可粘贴到「文件传输助手」。").font(.footnote) }
                            }
                        }
                    } else {
                        PowerBrowser(meter: model)
                        if model.message != nil {
                            Button("重试学校查询页") { model.start(reload: true) }
                            ShareLink(item: tangdaowanPowerPage) { Label("分享学校查询链接到微信", systemImage: "square.and.arrow.up") }
                        }
                    }
                } else {
                    Form {
                        Picker("楼号", selection:$building) {
                            ForEach(model.buildings, id:\.self) { Text($0).tag($0) }
                        }
                        TextField("本人房间号", text:$room)
                        Button("查询剩余电量") {
                            Task { await model.query(building: building, room: room.trimmingCharacters(in:.whitespacesAndNewlines)) }
                        }.disabled(model.working || building.isEmpty || room.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        if model.working { ProgressView() }
                        if let error = model.message { Text(error).foregroundStyle(.secondary) }
                        if let reading = model.reading, reading.room == room, reading.building == building {
                            LabeledContent("剩余电量",value:reading.amount)
                        }
                    }
                }
            }.navigationTitle("唐岛湾电量").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { model.onRead = onRead; model.start() }
            .onDisappear { model.stop() }
            .onChange(of:model.buildings) { _, items in if !items.contains(building) { building = items.first ?? "" } }
        }
    }
}

@MainActor
private final class PowerMeter: NSObject, ObservableObject, WKNavigationDelegate {
    let browser: WKWebView
    @Published var buildings: [String] = []
    @Published var message: String?
    @Published var working = false
    @Published var requiresSchoolUI = false
    @Published var wechatRequired = false
    @Published var reading: ElectricityReading?
    var onRead: ((ElectricityReading) -> Void)?
    private var selection: (building:String, room:String)?
    private let entry = tangdaowanPowerPage
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        browser = WKWebView(frame:.zero, configuration:config)
        super.init()
        browser.navigationDelegate = self
    }
    func start(reload: Bool = false) {
        if reload || browser.url == nil {
            message = nil
            browser.load(URLRequest(url: entry, timeoutInterval: 25))
        }
    }
    func stop() { browser.stopLoading(); selection = nil }
    private func official(_ url: URL?) -> Bool {
        guard let url else { return false }
        return ["http","https"].contains(url.scheme) && url.host == entry.host && url.user == nil && url.password == nil &&
            url.port == nil && url.path.lowercased() == entry.path.lowercased()
    }
    func query(building: String, room: String) async {
        guard official(browser.url), !working, buildings.contains(building), (1...40).contains(room.count) else { return }
        selection = (building,room)
        reading = nil; message = nil; working = true
        do {
            let submitted = try await browser.callAsyncJavaScript(#"""
                const f = document.querySelector('form#form1');
                if (!f || new URL(f.action).origin !== location.origin || new URL(f.action).pathname.toLowerCase() !== location.pathname.toLowerCase()) return false;
                const l = f.elements.namedItem('lou'), r = f.elements.namedItem('yonghu'), q = f.elements.namedItem('chaxun');
                if (!l || !r || !q || !Array.from(l.options).some(o=>o.value===building)) return false;
                l.value = building; r.value = room; q.click(); return true;
                """#,arguments:["building":building,"room":room],in:nil,contentWorld:.defaultClient)
            if submitted as? Bool != true { working = false; message = "请在学校表单内继续查询。"; requiresSchoolUI = true }
        } catch {
            // A form navigation may replace the page before JavaScript returns.
            if !browser.isLoading { working = false; message = "请核对学校表单再试。" }
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard official(webView.url) else {
            wechatRequired = webView.url?.host == "open.weixin.qq.com"
            requiresSchoolUI = true; working = false; return
        }
        Task {
            do {
                let result = try await browser.callAsyncJavaScript(#"""
                    const f = document.querySelector("form#form1"), l = f?.elements.namedItem("lou");
                    const opts = l ? Array.from(l.options).map(o=>o.value).filter(Boolean) : [];
                    const cells = Array.from(document.querySelectorAll("#yongdianGrid td")).map(n=>n.textContent.trim());
                    const n = cells.findIndex(s=>s.includes("当前剩余电量"));
                    const ids = n < 0 ? [] : cells.slice(n+2).filter(Boolean);
                    return {wechat: /请在微信客户端打开链接/.test((document.body?.innerText || "").replace(/\s+/g, "")),
                            buildings:opts, amount:n>=0?cells[n+1]:"", room:ids[1]||"", ambiguous:!!document.querySelector("#yonghuGridView")};
                    """#,arguments:[:],in:nil,contentWorld:.defaultClient)
                guard let body = result as? [String:Any], official(webView.url) else { return }
                if body["wechat"] as? Bool == true {
                    wechatRequired = true; requiresSchoolUI = true; working = false; return
                }
                let options = body["buildings"] as? [String] ?? []
                if !options.isEmpty { buildings = options }
                requiresSchoolUI = buildings.isEmpty
                if let selection {
                    let amount = (body["amount"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                    if body["ambiguous"] as? Bool == true {
                        requiresSchoolUI = true; message = "学校返回多个房间，请在学校页面选择你自己的房间。"
                    } else if body["room"] as? String == selection.room, amount.range(of:#"^[0-9]+(?:\.[0-9]+)?\s*度$"#,options:.regularExpression) != nil {
                        let value = ElectricityReading(room:selection.room, building:selection.building, amount:amount, date:Date())
                        reading = value; onRead?(value); message = nil; self.selection = nil
                    } else {
                        message = "未读到与该房间相符的电量，请核对楼号、房间号。"
                    }
                }
                working = false
            } catch { working = false; requiresSchoolUI = true }
        }
    }
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url, u.user == nil, u.password == nil,
              official(u) || (u.scheme == "https" && u.port == nil && ["open.weixin.qq.com","mp.weixin.qq.com","cas.upc.edu.cn"].contains(u.host ?? "")) else {
            decisionHandler(.cancel); message = "请从学校电费服务完成微信授权。"; working = false; return
        }
        decisionHandler(.allow)
    }
    func webView(_ view: WKWebView,didFailProvisionalNavigation navigation: WKNavigation!,withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { message = "学校电费页面连接失败，请检查校园网络。"; working = false }
    }
}

private struct PowerBrowser: UIViewRepresentable {
    let meter: PowerMeter
    func makeUIView(context: Context) -> WKWebView { meter.browser }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
