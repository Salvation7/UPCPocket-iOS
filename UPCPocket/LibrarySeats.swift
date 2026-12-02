import SwiftUI
import UIKit
import WebKit

private enum SeatBranch: String, CaseIterable, Identifiable {
    case east = "seat", qiushi = "seatengine"
    static let institution = "e32f8fbde51f9dba"
    var id: Self { self }
    var title: String { self == .east ? "古镇口东区" : "求是" }
    var indexURL: URL {
        url(page: "index", fields: [("fidEnc", Self.institution),
                                     ("mappId", self == .east ? "4197453" : "20853788")])
    }
    func roomURL(_ room: SeatRoom, day: String) -> URL {
        url(page: "select", fields: [("id", room.id), ("deptIdEnc", Self.institution),
                                     ("fidEnc", Self.institution), ("day", day)])
    }
    func contains(_ url: URL) -> Bool {
        CampusServiceEntry.httpsHost(url) == "office.chaoxing.com" && url.path.hasPrefix("/front/third/apps/\(rawValue)/")
    }
    private func url(page: String, fields: [(String, String)]) -> URL {
        let all = fields + (self == .qiushi ? [("seatId", "4258")] : [])
        return URL(string: "https://office.chaoxing.com/front/third/apps/\(rawValue)/\(page)?"
                   + CampusSpaceHTTP.query(all))!
    }
}

// The school pages keep their own cookies. Read-only requests run in the signed-in
// origin and never export a cookie, password or authorization token to Swift.
@MainActor
private final class SeatPageSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let browser: CampusWebPopupHost
    var web: WKWebView { browser.activeWebView }
    @Published var problem: String?
    @Published private(set) var address: String?
    @Published private(set) var finishedPage: URL?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = CampusIdentity.website
        let root = WKWebView(frame: .zero, configuration: config)
        browser = CampusWebPopupHost(root: root)
        super.init()
        root.navigationDelegate = self
        root.uiDelegate = self
        root.allowsBackForwardNavigationGestures = true
        browser.didRestorePage = { [weak self] page in self?.show(page) }
    }

    func open(_ url: URL) {
        browser.dismissPopups()
        problem = nil
        address = nil
        finishedPage = nil
        browser.root.load(URLRequest(url: url))
    }

    func verifyIdentity(branch: SeatBranch) async throws {
        let script = """
        if (location.origin !== 'https://office.chaoxing.com' || !location.pathname.startsWith(branchPath)) return false;
        const info = typeof userLoginInfo === 'undefined' ? null : userLoginInfo;
        const sno = info?.userInfo?.sno;
        return (typeof sno === 'string' || typeof sno === 'number') && String(sno).trim().length > 0;
        """
        let page = web
        let branchPath = "/front/third/apps/\(branch.rawValue)/"
        let value = try await page.callAsyncJavaScript(script, arguments: ["branchPath": branchPath], in: nil, contentWorld: .page)
        guard page === web, value as? Bool == true else { throw CampusSpaceError.loginRequired }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        browser.openPopup(configuration: configuration, from: webView)
    }
    func webViewDidClose(_ webView: WKWebView) { browser.closePopup(webView) }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === web {
            finishedPage = nil
            show(webView)
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === web { finishedPage = webView.url }
    }
    private func show(_ page: WKWebView) {
        problem = nil
        address = page.url.flatMap(CampusServiceEntry.displayAddress)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === web, (error as NSError).code != NSURLErrorCancelled { problem = "加载学校页面失败，请检查网络或重试。" }
    }

    private func presenter() -> UIViewController? {
        var current = web.window?.rootViewController
        while let next = current?.presentedViewController { current = next }
        return current
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let current = presenter() else { completionHandler(); return }
        let panel = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        panel.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        current.present(panel, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let current = presenter() else { completionHandler(false); return }
        let panel = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        panel.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        panel.addAction(UIAlertAction(title: "确认", style: .default) { _ in completionHandler(true) })
        current.present(panel, animated: true)
    }

    func read(_ branch: SeatBranch, endpoint: String, fields: [(String, String)], post: Bool = false) async throws -> Any {
        let allowed = ["room/list", "room/info", "getdrawseat", "getusedseatnums"]
        guard allowed.contains(endpoint) else { throw CampusSpaceError.invalidResponse }
        let page = web
        guard let url = page.url, branch.contains(url) else { throw CampusSpaceError.loginRequired }
        let query = CampusSpaceHTTP.query(fields)
        let path = "/data/apps/\(branch.rawValue)/\(endpoint)"
        let args: [String: Any] = ["path": post ? path : path + "?" + query, "form": post ? query : ""]
        let source = """
        if (location.origin !== "https://office.chaoxing.com") return {status: 403};
        const options = {credentials: "same-origin", redirect: "manual", cache: "no-store",
                         headers: {Accept: "application/json"}};
        if (form) {
          options.method = "POST";
          options.headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8";
          options.body = form;
        }
        const controller = new AbortController();
        options.signal = controller.signal;
        const timer = setTimeout(() => controller.abort(), 18000);
        try {
          const reply = await fetch(path, options);
          if (!reply.ok) return {status: reply.status};
          if (Number(reply.headers.get("Content-Length")) > 2097152) return {status: 413};
          const body = await reply.text();
          if (body.length > 2097152) return {status: 413};
          return {status: reply.status, body};
        } finally { clearTimeout(timer); }
        """
        let value = try await page.callAsyncJavaScript(source, arguments: args, in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard page === web, page.url == url else { throw CampusSpaceError.loginRequired }
        guard let result = value as? [String: Any], let status = result["status"] as? Int else {
            throw CampusSpaceError.unavailable
        }
        if [0, 401, 403].contains(status) { throw CampusSpaceError.loginRequired }
        if status == 429 { throw CampusSpaceError.rateLimited }
        guard status == 200, let raw = result["body"] as? String else { throw CampusSpaceError.unavailable }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") { throw CampusSpaceError.loginRequired }
            throw CampusSpaceError.invalidResponse
        }
        return try CampusSeatProtocol.chaoxingData(obj)
    }
}

private struct OfficialSeatPage: UIViewRepresentable {
    let session: SeatPageSession
    func makeUIView(context: Context) -> CampusWebPopupHost { session.browser }
    func updateUIView(_ uiView: CampusWebPopupHost, context: Context) {}
}

private enum SeatCatalog {
    @MainActor static func rooms(session: SeatPageSession, branch: SeatBranch, date: Date) async throws -> [SeatRoom] {
        var fields = [("time",""), ("cpage","1"), ("pageSize","100"), ("firstLevelName",""),
                      ("secondLevelName",""), ("thirdLevelName",""), ("day",CampusSpaceDate.day(date)),
                      ("deptIdEnc",SeatBranch.institution)]
        if branch == .qiushi { fields.append(("seatId","4258")) }
        let value = try await session.read(branch, endpoint: "room/list", fields: fields)
        return try CampusSeatProtocol.rooms(value, date: date)
    }

    @MainActor static func layout(session: SeatPageSession, branch: SeatBranch, room: SeatRoom, date: Date) async throws -> RoomLayout {
        let detail = try await session.read(branch, endpoint: "room/info", fields: [("id",room.id),("fidEnc",SeatBranch.institution)], post: true)
        let map = try await session.read(branch, endpoint: "getdrawseat", fields: [("id",room.id)])
        return try CampusSeatProtocol.layout(detail: detail, map: map, room: room, date: date)
    }

    @MainActor static func occupied(session: SeatPageSession, branch: SeatBranch, room: SeatRoom,
                                    date: Date, interval: SeatInterval) async throws -> Set<String> {
        let fields = [("roomId",room.id), ("startTime",CampusSpaceDate.clock(interval.start)),
                      ("endTime",CampusSpaceDate.clock(interval.end)), ("day",CampusSpaceDate.day(date)),
                      branch == .east ? ("fidEnc", SeatBranch.institution) : ("seatId", "4258")]
        let value = try await session.read(branch, endpoint: "getusedseatnums", fields: fields)
        return try CampusSeatProtocol.occupied(value)
    }
}

struct NativeLibrarySeatsView: View {
    @AppStorage("pocket.preferredCampus") private var preferred = "唐岛湾"
    var body: some View {
        List {
            if preferred != "古镇口" { tangdaowan }
            Section("古镇口校区") {
                ForEach(SeatBranch.allCases) { branch in
                    NavigationLink {
                        NativeLibraryRoomsView(branch: branch)
                    } label: {
                        Label("\(branch.title)座位", systemImage: "chair.lounge")
                    }
                }
            }
            if preferred == "古镇口" { tangdaowan }
            Section {
                CampusBrowserLink(url: URL(string: "https://library.upc.edu.cn/")!) { Text("图书馆官网") }
            }
        }
        .navigationTitle("图书馆")
    }
    private var tangdaowan: some View {
        Section("唐岛湾校区") {
            NavigationLink { TangdaowanRecordsView() } label: {
                Label("我的预约", systemImage: "calendar")
            }
            NavigationLink { TangdaowanSeatFinder() } label: {
                Label("座位图与按时段找座", systemImage: "chair.lounge")
            }
        }
    }
}

private struct TangdaowanRecordsView: View {
    @State private var current: [LibraryReservationRecord]?
    @State private var history: [LibraryReservationRecord]?
    @State private var historyPage = 1
    @State private var open = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Button("从馆方页面读取") {
                    current = nil; history = nil; error = nil; open = true
                }
            } footer: {
                Text("在馆方页面登录并打开当前预约或历史预约。返回后可查看刚加载的记录。")
            }
            if let current { section("当前预约", rows: current) }
            if let history { section("历史预约 · 第 \(historyPage) 页", rows: history) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle("唐岛湾预约记录")
        .sheet(isPresented: $open) {
            NavigationStack {
                LibraryRecordsPage { page, root in
                    do {
                        let rows = try LibraryReservationRecord.parse(root, history: page != nil)
                        if let page { history = rows; historyPage = page } else { current = rows }
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                        if case CampusSpaceError.loginRequired = error { current = nil; history = nil }
                        else if page == nil { current = nil } else { history = nil }
                    }
                } reset: { current = nil; history = nil }
                .navigationTitle("馆方预约记录").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("返回记录") { open = false } }
            }
        }
    }

    private func section(_ title: String, rows: [LibraryReservationRecord]) -> some View {
        Section(title) {
            if rows.isEmpty { Text("暂无记录") }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.location)
                    Text([row.day, row.begin + "–" + row.end, row.status].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LibraryRecordsPage: UIViewRepresentable {
    let receive: (Int?, [String: Any]) -> Void
    let reset: () -> Void
    var receiveSeats: ((String, Result<[[String: Any]], Error>) -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CampusWebPopupHost {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = CampusIdentity.website
        let controller = config.userContentController
        controller.add(context.coordinator, name: "libraryRecords")
        controller.addUserScript(WKUserScript(source: Self.recordObserver, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        let browser = CampusWebPopupHost(root: web)
        context.coordinator.browser = browser
        web.load(URLRequest(url: URL(string: "https://libspace.upc.edu.cn/libseat/")!))
        return browser
    }
    func updateUIView(_ browser: CampusWebPopupHost, context: Context) {}
    static func dismantleUIView(_ browser: CampusWebPopupHost, coordinator: Coordinator) {
        browser.root.configuration.userContentController.removeScriptMessageHandler(forName: "libraryRecords")
        browser.dismantle()
    }
    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        let owner: LibraryRecordsPage
        weak var browser: CampusWebPopupHost?
        init(_ owner: LibraryRecordsPage) { self.owner = owner }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            browser?.openPopup(configuration: configuration, from: webView)
        }
        func webViewDidClose(_ webView: WKWebView) { browser?.closePopup(webView) }
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            CampusServerTrust.complete(challenge, completionHandler)
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard browser?.activeWebView === webView, let url = webView.url else { return }
            if CampusServiceEntry.httpsHost(url) != "libspace.upc.edu.cn" || url.path.contains("/login") { owner.reset() }
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == "libspace.upc.edu.cn",
                  let webView = message.webView, browser?.activeWebView === webView,
                  let url = webView.url, CampusServiceEntry.httpsHost(url) == origin.host,
                  let body = message.body as? [String: Any], let kind = body["kind"] as? String,
                  let root = body["root"] as? [String: Any] else { return }
            if kind == "layout" || kind == "search" {
                guard let scope = body["scope"] as? String, scope.count <= 100,
                      let status = body["httpStatus"] as? Int else { return }
                owner.receiveSeats?(scope, Result {
                    try CampusSeatProtocol.tangdaowanSeats(root, status: status, items: body["items"])
                })
                return
            }
            if kind == "current" { owner.receive(nil, root) }
            else if kind == "history", let page = body["page"] as? Int, (1...100_000).contains(page) { owner.receive(page, root) }
        }
    }
    // Observe only records the official client already requested. Keep its session and requests inside WebKit.
    private static let recordObserver = #"""
    (() => {
      const origin = "https://libspace.upc.edu.cn";
      if (location.origin !== origin) return;
      function recordPage(raw) {
        try {
          const u = new URL(raw,location.href);
          if (u.origin !== origin) return null;
          if (u.pathname === "/rest/v2/user/reservations") return {kind:"current"};
          const layout = /^\/rest\/v2\/room\/layoutByDate\/(\d{1,10})\/(\d{4}-\d{2}-\d{2})$/.exec(u.pathname);
          if (layout) return {kind:"layout",scope:layout[2]+" · 阅览室 "+layout[1]};
          const search = /^\/rest\/v2\/searchSeats\/(\d{4}-\d{2}-\d{2})\/(\d{1,4})\/(\d{1,4})$/.exec(u.pathname);
          if (search) {
            const clock = n => String(Math.floor(n/60)).padStart(2,"0")+":"+String(n%60).padStart(2,"0");
            return {kind:"search",scope:search[1]+" · "+clock(+search[2])+"–"+clock(+search[3])};
          }
          const history = /^\/rest\/v2\/history\/([1-9]\d{0,4})\/[1-9]\d{0,3}$/.exec(u.pathname);
          return history ? {kind:"history",page:Number(history[1])} : null;
        } catch { return null; }
      }
      function publish(page, raw, status) {
        if (!page) return;
        const envelope = { ...page, root: {} };
        const isSeatQuery = page.kind === "layout" || page.kind === "search";
        if (isSeatQuery) envelope.httpStatus = status;
        try {
          if (status === 401 || status === 403) envelope.root.code = 12;
          else if (status === 200) {
            const obj = typeof raw === "string" ? JSON.parse(raw) : raw;
            for (const k of ["code","status","success"]) if (["string","boolean","number"].includes(typeof obj[k])) envelope.root[k] = obj[k];
            if (isSeatQuery) {
              const rawSeats = page.kind==="layout" ? obj.data?.layout : obj.data?.seats;
              if (rawSeats && typeof rawSeats==="object" && Object.keys(rawSeats).length <= 4000) {
                const clean = [];
                for (const [key,seat] of Object.entries(rawSeats)) {
                  if (!seat || String(seat.type || "seat").toLowerCase()!=="seat" || !seat.id) continue;
                  const row=seat.row ?? (key.includes("_") ? key.split("_")[0] : Math.floor(+key/1000));
                  const col=seat.col ?? (key.includes("_") ? key.split("_")[1] : +key%1000);
                  const yes = v => v===true || v===1 || v==="true" || v==="1";
                  clean.push({id:String(seat.id).slice(0,40),name:String(seat.name||seat.id).slice(0,80), row:+row,col:+col,
                      free:yes(seat.enabled) && [false,0,"false","0"].includes(seat.local) && ["FREE","YESSELECT"].includes(seat.status)});
                }
                envelope.items = clean;
              }
            } else {
              const rows = page.kind === "history" ? obj.data?.reservations : obj.data;
              if (rows === null && page.kind === "current") envelope.root.data = null;
              if (Array.isArray(rows) && rows.length <= 500) {
                const list = rows.map(row => {
                  const record = {};
                  for (const k of ["id","date","onDate","begin","end","location","loc","stat","status"])
                    if (row && ["number","string"].includes(typeof row[k]) && String(row[k]).length<=500) record[k] = row[k];
                  return record;
                });
                envelope.root.data = page.kind === "history" ? {reservations:list} : list;
              }
            }
          }
        } catch {}
        window.webkit.messageHandlers.libraryRecords.postMessage(envelope);
      }
      const xhrOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method,url,...args) {
        const page = method.toUpperCase() === "GET" ? recordPage(url) : null;
        if (page) this.addEventListener("loadend", () => {
          try { publish(page, this.response, this.status); } catch {}
        }, {once:true});
        return xhrOpen.call(this,method,url,...args);
      };
      const fetchPage = window.fetch;
      window.fetch = function(input,opts) {
        const page = (opts?.method || input?.method || "GET").toUpperCase() === "GET" ? recordPage(input?.url || input) : null;
        const pending = fetchPage.call(this,input,opts);
        if (page) pending.then(response => {
          if (Number(response.headers.get("Content-Length"))>2097152) return publish(page,null,413);
          response.clone().text().then(s=>publish(page,s.length<=2097152?s:null,response.status)).catch(()=>publish(page,null,0));
        }, ()=>publish(page,null,0));
        return pending;
      };
    })()
    """#
}

private struct SeatBrowserSheet: View {
    @ObservedObject var session: SeatPageSession
    let title: String
    let closeTitle: String
    let close: () -> Void
    var body: some View {
        NavigationStack {
            VStack {
                if let address = session.address {
                    Text(address).font(.caption).foregroundStyle(.secondary)
                }
                if let problem = session.problem {
                    HStack { Text(problem).font(.footnote); Button("重试") { session.problem = nil; session.web.reload() } }.padding()
                }
                OfficialSeatPage(session: session)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(closeTitle, action: close) } }
        }
    }
}

private struct NativeLibraryRoomsView: View {
    let branch: SeatBranch
    @StateObject private var session = SeatPageSession()
    @State private var date = Date()
    @State private var login = false
    @State private var records = false
    @State private var didSignIn = false
    @State private var verifying = false
    @State private var triedSharedLogin = false
    @State private var rooms: [SeatRoom]?
    @State private var error: String?
    @State private var revision = UUID()
    @State private var loading = false

    var body: some View {
        List {
            Section {
                DatePicker("预约日期", selection: $date, in: dateRange, displayedComponents: [.date])
                Button(didSignIn ? "重新登录学校座位系统" : "登录学校座位系统") {
                    didSignIn = false
                    verifying = false
                    rooms = nil
                    error = nil
                    loading = false
                    revision = UUID()
                    session.open(branch.indexURL)
                    login = true
                }
                if verifying { ProgressView("正在验证登录") }
                if didSignIn {
                    Button("刷新区域") { rooms = nil; revision = UUID() }.disabled(loading)
                }
                Button("打开馆方网页选座与管理预约") {
                    session.open(branch.indexURL)
                    records = true
                }
            }
            if loading { ProgressView("读取座位区域") }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let rooms {
                Section("当日开放区域") {
                    if rooms.isEmpty { Text("当日没有开放区域") }
                    ForEach(rooms) { room in
                        NavigationLink {
                            NativeRoomSeatsView(session: session, branch: branch, room: room, date: date)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(room.name)
                                Text([room.capacity.map { "共 \($0) 座" }, room.occupied.map { "当前已用 \($0) 座" }]
                                    .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(branch.title)
        .environment(\.timeZone, CampusSpaceDate.zone)
        .onChange(of: date) { _, _ in rooms = nil; error = nil; revision = UUID() }
        .task {
            guard !triedSharedLogin else { return }
            triedSharedLogin = true
            session.open(branch.indexURL)
        }
        .onChange(of: session.finishedPage) { _, page in
            guard !login, !records, !didSignIn, !verifying, let page, branch.contains(page) else { return }
            verifying = true
            revision = UUID()
        }
        .task(id: revision) {
            guard didSignIn || verifying else { return }
            let id = revision
            loading = true
            error = nil
            defer { if id == revision { loading = false } }
            do {
                if verifying { try await session.verifyIdentity(branch: branch) }
                let items = try await SeatCatalog.rooms(session: session, branch: branch, date: date)
                if !Task.isCancelled, id == revision { verifying = false; didSignIn = true; rooms = items }
            } catch {
                if !Task.isCancelled, id == revision {
                    verifying = false
                    if case CampusSpaceError.loginRequired = error { didSignIn = false }
                    self.error = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $login) {
            SeatBrowserSheet(session: session, title: "学校登录", closeTitle: "返回查询") {
                login = false
                rooms = nil
                verifying = true
                revision = UUID()
            }
        }
        .sheet(isPresented: $records, onDismiss: {
            rooms = nil
            if !didSignIn, let page = session.finishedPage, branch.contains(page) { verifying = true }
            revision = UUID()
        }) {
            SeatBrowserSheet(session: session, title: "馆方选座与预约", closeTitle: "返回") { records = false }
        }
    }
    private var dateRange: ClosedRange<Date> {
        let today = CampusSpaceDate.calendar.startOfDay(for: Date())
        return today...CampusSpaceDate.calendar.date(byAdding: .day, value: 2, to: today)!.addingTimeInterval(-1)
    }
}

private struct SeatSelection: Identifiable {
    let id: String
    let interval: SeatInterval
}

private struct NativeRoomSeatsView: View {
    @ObservedObject var session: SeatPageSession
    let branch: SeatBranch
    let room: SeatRoom
    let date: Date
    @State private var layout: RoomLayout?
    @State private var start = 0
    @State private var end = 0
    @State private var occupied: Set<String>?
    @State private var requestedInterval: SeatInterval?
    @State private var queryID = UUID()
    @State private var loadID = UUID()
    @State private var loadingLayout = true
    @State private var querying = false
    @State private var showMap = false
    @State private var freeOnly = true
    @State private var showHidden = false
    @AppStorage private var hiddenData: Data
    @State private var error: String?
    @State private var selected: SeatSelection?
    @State private var official: SeatSelection?

    init(session: SeatPageSession, branch: SeatBranch, room: SeatRoom, date: Date) {
        self.session = session
        self.branch = branch
        self.room = room
        self.date = date
        _hiddenData = AppStorage(wrappedValue: Data(), "upc.library.hidden.\(branch.rawValue).\(room.id)")
    }

    private var hiddenSeats: Set<String> {
        (try? JSONDecoder().decode(Set<String>.self, from: hiddenData)) ?? []
    }

    private func toggleHidden(_ id: String) {
        var hidden = hiddenSeats
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
        if let data = try? JSONEncoder().encode(hidden) { hiddenData = data }
    }

    var body: some View {
        List {
            Section {
                Text(CampusSpaceDate.day(date))
                if loadingLayout { ProgressView("读取房间布局与开放时间") }
                if let layout { controls(layout) }
                if let error { Text(error).foregroundStyle(.secondary) }
                if layout == nil && !loadingLayout { Button("重新读取房间") { loadID = UUID() } }
            }
            if let layout, let occupied, let interval = requestedInterval {
                Section {
                    Picker("座位显示", selection: $showMap) {
                        Text("列表").tag(false)
                        Text("座位图").tag(true)
                    }.pickerStyle(.segmented)
                    let blocked = occupied.union(layout.disabled)
                    let hidden = hiddenSeats
                    let visible = layout.seats.filter { showHidden || !hidden.contains($0.id) }
                    let available = layout.seats.filter { !blocked.contains($0.id) }
                    Text("\(interval.label) · 可选 \(available.count) / \(layout.seats.count) 座")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if !hidden.isEmpty {
                        Toggle("显示本机隐藏的座位（\(hidden.count)）", isOn: $showHidden)
                    }
                    if showMap {
                        RoomSeatMap(seats: layout.seats, hidden: showHidden ? [] : hidden, blocked: blocked) { id in choose(id, interval: interval) }
                        Text("点选绿色座位可查看预约信息。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Toggle("只看可选座位", isOn: $freeOnly)
                        ForEach(visible.filter { !freeOnly || !blocked.contains($0.id) }) { seat in
                            let unavailable = blocked.contains(seat.id)
                            Button {
                                choose(seat.id, interval: interval)
                            } label: {
                                HStack {
                                    Text("\(seat.id) 号座")
                                    if hidden.contains(seat.id) { Image(systemName: "eye.slash").accessibilityLabel("本机隐藏") }
                                    Spacer()
                                    Text(layout.disabled.contains(seat.id) ? "停用" : (unavailable ? "已占用" : "可选"))
                                        .foregroundStyle(.secondary).font(.caption)
                                }
                            }.disabled(unavailable)
                            .swipeActions {
                                Button(hidden.contains(seat.id) ? "取消隐藏" : "本机隐藏") { toggleHidden(seat.id) }
                                    .tint(.indigo)
                            }
                        }
                    }
                } header: { Text("座位") }
            }
        }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: loadID) {
            loadingLayout = true
            error = nil
            defer { if !Task.isCancelled { loadingLayout = false } }
            do {
                let detail = try await SeatCatalog.layout(session: session, branch: branch, room: room, date: date)
                try Task.checkCancellation()
                layout = detail
                start = starts(detail).first ?? 0
                end = ends(detail, from: start).first ?? 0
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onChange(of: start) { _, start in
            resetQuery()
            if let layout { end = ends(layout, from: start).first ?? 0 }
        }
        .onChange(of: end) { _, _ in resetQuery() }
        .task(id: queryID) {
            guard let interval = requestedInterval else { return }
            let id = queryID
            querying = true
            defer { if id == queryID { querying = false } }
            do {
                let used = try await SeatCatalog.occupied(session: session, branch: branch, room: room, date: date, interval: interval)
                if !Task.isCancelled, id == queryID { occupied = used }
            } catch {
                if !Task.isCancelled, id == queryID { self.error = error.localizedDescription }
            }
        }
        .alert("前往馆方确认预约？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
               presenting: selected) { seat in
            Button("打开该区域的预约页") {
                session.open(branch.roomURL(room, day: CampusSpaceDate.day(date)))
                official = seat
            }
            Button("返回", role: .cancel) {}
        } message: { seat in
            Text("\(room.name) · \(seat.id) 号\n\(CampusSpaceDate.day(date)) \(seat.interval.label)\n请在馆方页面核对座位和时段，并完成提交。")
        }
        .sheet(item: $official, onDismiss: { resetQuery() }) { seat in
            VStack(spacing: 0) {
                Text("\(seat.id) 号 · \(CampusSpaceDate.day(date)) · \(seat.interval.label)")
                    .font(.subheadline).padding(10)
                SeatBrowserSheet(session: session, title: "馆方预约", closeTitle: "返回") { official = nil }
            }
        }
    }

    @ViewBuilder private func controls(_ detail: RoomLayout) -> some View {
        Text("开放时间 \(detail.hours.label)")
        let options = starts(detail)
        if !detail.open {
            Text("馆方尚未开放本区域选座或未提供完整的预约规则。").foregroundStyle(.secondary)
        } else if options.isEmpty {
            Text("当前日期没有符合时长要求的时段。").foregroundStyle(.secondary)
        } else {
            Picker("开始", selection: $start) {
                ForEach(options, id: \.self) { Text(CampusSpaceDate.clock($0)).tag($0) }
            }
            Picker("结束", selection: $end) {
                ForEach(ends(detail, from: start), id: \.self) { Text(CampusSpaceDate.clock($0)).tag($0) }
            }
            Button {
                resetQuery()
                requestedInterval = SeatInterval(start: start, end: end)
            } label: {
                if querying { ProgressView("正在读取占用情况") } else { Label("查询此时段", systemImage: "magnifyingglass") }
            }.disabled(querying || !options.contains(start) || !ends(detail, from: start).contains(end))
        }
    }
    private func choose(_ seat: String, interval: SeatInterval) {
        guard let layout, let occupied, layout.open, !occupied.contains(seat), !layout.disabled.contains(seat),
              let latest = requestedInterval, latest == interval, future(interval.start) else {
            resetQuery()
            error = "请重新选择有效时段后查询。"
            return
        }
        selected = SeatSelection(id: seat, interval: interval)
    }
    private func future(_ minute: Int) -> Bool {
        CampusSpaceDate.calendar.startOfDay(for: date).addingTimeInterval(Double(minute) * 60) >= Date()
    }
    private func starts(_ layout: RoomLayout) -> [Int] {
        let shortest = max(layout.step, (layout.minimum + layout.step - 1) / layout.step * layout.step)
        guard shortest <= layout.maximum else { return [] }
        return stride(from: layout.hours.start, to: layout.hours.end, by: layout.step)
            .filter { future($0) && $0 + shortest <= layout.hours.end }
    }
    private func ends(_ layout: RoomLayout, from start: Int) -> [Int] {
        guard start >= layout.hours.start, start < layout.hours.end else { return [] }
        return stride(from: start + layout.step, through: layout.hours.end, by: layout.step)
            .filter { $0 - start >= layout.minimum && $0 - start <= layout.maximum }
    }
    private func resetQuery() {
        queryID = UUID()
        requestedInterval = nil
        querying = false
        occupied = nil
        error = nil
    }
}

private struct RoomSeatMap: View {
    let seats: [SeatPosition]
    let hidden: Set<String>
    let blocked: Set<String>
    let choose: (String) -> Void
    var body: some View {
        let bounds = seats.reduce(CGRect.null) { $0.union($1.frame) }
        if bounds.width > 0, bounds.height > 0, !bounds.isNull {
            GeometryReader { proxy in
                chart(size: proxy.size, bounds: bounds)
            }.frame(height: 290)
        }
    }

    private func chart(size: CGSize, bounds: CGRect) -> some View {
        let scale = max(0, min((size.width - 12) / bounds.width, (size.height - 12) / bounds.height))
        let offset = CGPoint(x: (size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                             y: (size.height - bounds.height * scale) / 2 - bounds.minY * scale)
        return Canvas { context, _ in
            for seat in seats where !hidden.contains(seat.id) {
                draw(seat, context: context, scale: scale, offset: offset)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in
            guard scale > 0 else { return }
            let local = CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale)
            if let seat = seats.last(where: { !hidden.contains($0.id) && contains($0, point: local) }),
               !blocked.contains(seat.id) { choose(seat.id) }
        }
        .accessibilityLabel("座位分布图，可切换到列表逐座选择")
    }

    private func draw(_ seat: SeatPosition, context: GraphicsContext, scale: CGFloat, offset: CGPoint) {
        var canvas = context
        canvas.translateBy(x: offset.x + seat.frame.midX * scale, y: offset.y + seat.frame.midY * scale)
        canvas.rotate(by: .degrees(seat.rotation))
        let width = seat.frame.width * scale
        let height = seat.frame.height * scale
        let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        let color: Color = blocked.contains(seat.id) ? .gray : .green
        canvas.fill(Path(roundedRect: rect, cornerRadius: min(width, height) * 0.14), with: .color(color))
        if width >= 22, height >= 13 {
            let text = Text(verbatim: seat.id).font(.system(size: min(12, height * 0.55)))
            canvas.draw(text, at: CGPoint.zero)
        }
    }

    private func contains(_ seat: SeatPosition, point: CGPoint) -> Bool {
        let dx = Double(point.x - seat.frame.midX)
        let dy = Double(point.y - seat.frame.midY)
        let angle = seat.rotation * Double.pi / 180
        return abs(dx * cos(angle) + dy * sin(angle)) <= Double(seat.frame.width) / 2 &&
            abs(dy * cos(angle) - dx * sin(angle)) <= Double(seat.frame.height) / 2
    }
}

private struct TangdaowanSeatFinder: View {
    struct Seat: Identifiable {
        let id: String
        let name: String
        let position: SeatPosition?
        let free: Bool
        init?(_ object: [String:Any]) {
            guard let id = object["id"] as? String, let name = object["name"] as? String,
                  !id.isEmpty, let free = object["free"] as? Bool else { return nil }
            self.id = id; self.name = name; self.free = free
            if let row = object["row"] as? Int, let col = object["col"] as? Int,
               (0...200).contains(row), (0...200).contains(col) {
                position = SeatPosition(id: id, frame: CGRect(x: CGFloat(col * 24), y: CGFloat(row * 24), width: 20, height: 20), rotation: 0)
            } else { position = nil }
        }
    }
    @State private var official = true
    @State private var seats: [Seat] = []
    @State private var scope = ""
    @State private var queryError: String?
    @State private var selected: Seat?
    @State private var onlyFree = false
    @State private var showHidden = false
    @State private var search = ""
    @AppStorage("library.tdw.hidden.v1") private var savedHidden = Data()
    private var hidden: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: savedHidden)) ?? [] }
    private func pick(_ id: String) { selected = seats.first { $0.id == id } }
    var body: some View {
        VStack(spacing: 0) {
            Picker("视图", selection: $official) {
                Text("馆方查询与预约").tag(true)
                Text("座位图与列表").tag(false)
            }.pickerStyle(.segmented).padding(.horizontal)
            if let selected {
                Text("选中 \(selected.name) · \(scope)").font(.subheadline).padding(6)
            }
            if let queryError {
                Text(queryError).font(.footnote).foregroundStyle(.secondary).padding(8)
            }
            ZStack {
                LibraryRecordsPage(receive: { _, _ in }, reset: {
                    seats = []
                    selected = nil
                    scope = ""
                    queryError = nil
                }, receiveSeats: { label, result in
                    selected = nil
                    switch result {
                    case .success(let raw):
                        var seen = Set<String>()
                        seats = raw.compactMap(Seat.init)
                            .filter { seen.insert($0.id).inserted }
                            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                        scope = label
                        queryError = nil
                    case .failure(let error):
                        seats = []
                        scope = ""
                        queryError = error.localizedDescription
                    }
                })
                .opacity(official ? 1 : 0).allowsHitTesting(official).accessibilityHidden(!official)
                if !official {
                    List {
                        if scope.isEmpty {
                            if queryError == nil {
                                Text("先在馆方页登录并选择阅览室，或按日期和时段查询。这里显示馆方刚返回的座位。")
                            }
                            Button("打开馆方查询") { official = true }
                        } else {
                            Section(scope) {
                                if seats.isEmpty { Text("没有找到座位") }
                                TextField("搜索座号", text: $search)
                                Toggle("只看可用座位", isOn: $onlyFree)
                                if !hidden.isEmpty { Toggle("显示已隐藏", isOn: $showHidden) }
                                let blocked = Set(seats.filter { !$0.free }.map(\.id))
                                let excluded = showHidden ? Set<String>() : hidden
                                if scope.contains("阅览室") {
                                    RoomSeatMap(seats: seats.compactMap(\.position), hidden: excluded, blocked: blocked, choose: pick)
                                }
                                if selected != nil {
                                    Button("返回馆方核对座号、时段并预约") { official = true }
                                }
                                ForEach(seats.filter { !excluded.contains($0.id) && (!onlyFree || $0.free) && (search.isEmpty || $0.name.localizedStandardContains(search)) }) { seat in
                                    Button {
                                        if seat.free { selected = seat }
                                    } label: {
                                        LabeledContent(seat.name, value: seat.free ? "可用" : "不可选")
                                    }.swipeActions {
                                        Button(hidden.contains(seat.id) ? "显示" : "隐藏") {
                                            var set = hidden
                                            if set.contains(seat.id) { set.remove(seat.id) } else { set.insert(seat.id) }
                                            if let data = try? JSONEncoder().encode(set) { savedHidden = data }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }.navigationTitle("唐岛湾选座").navigationBarTitleDisplayMode(.inline)
    }
}
