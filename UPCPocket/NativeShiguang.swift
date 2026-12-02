import SwiftUI
import WebKit

private enum ActivityTab: String, CaseIterable { case all = "活动", mine = "我的参与", credit = "学分学时" }
private enum ActivityKind: String, CaseIterable { case all = "全部", campus = "校园活动", practice = "社会实践" }
private struct ActivityRow: Identifiable {
    let id: Int
    let title: String
    let note: String
    let activityID: String?
    let practice: Bool
    let endDate: Date?
}

@MainActor
private final class ActivityHTMLReader: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private var ready: CheckedContinuation<Void, Error>?
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready?.resume(); ready = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        ready?.resume(throwing: error); ready = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        ready?.resume(throwing: error); ready = nil
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready?.resume(throwing: CampusOnlineFailure.unavailable); ready = nil
    }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
    func decode(_ data: Data, kind: String) async throws -> [String: Any] {
        guard let html = String(data: data, encoding: .utf8) else { throw CampusOnlineFailure.changed }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
           String(describing: json["sessionOutFlag"] ?? "").lowercased() == "true" || (json["sessionOutFlag"] as? Bool) == true {
            throw CampusOnlineFailure.login
        }
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            web.loadHTMLString("<html><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'\"></head><body></body></html>", baseURL: nil)
        }
        try Task.checkCancellation()
        let decoded = try await web.callAsyncJavaScript(Self.parser, arguments: ["html":html,"kind":kind], in: nil, contentWorld: .defaultClient)
        guard let result = decoded as? [String:Any] else { throw CampusOnlineFailure.changed }
        if result["login"] != nil { throw CampusOnlineFailure.login }
        guard result["rows"] != nil else { throw CampusOnlineFailure.changed }
        return result
    }

    // Read text from an inert document, never attach the school's HTML to the live view.
    private static let endTimeParser = #"""
    function eventEnd(range, explicitEnd) {
      const date = "(\\d{4}(?:[-/.]\\d{1,2}[-/.]\\d{1,2}|年\\d{1,2}月\\d{1,2}日))";
      const time = "((?:[01]?\\d|2[0-3]):[0-5]\\d)";
      function instant(day, clock) {
        const [y,m,d] = day.match(/\d+/g).map(Number), [h,n] = clock.split(":").map(Number);
        const stamp = new Date(Date.UTC(y,m-1,d,h,n));
        if (y < 1000 || stamp.getUTCFullYear() !== y || stamp.getUTCMonth() !== m-1 || stamp.getUTCDate() !== d) return null;
        return stamp.getTime()/1000 - 8*3600;
      }
      const pair = new RegExp("^"+date+"\\s+"+time+"\\s*(?:至|到|[-~～—–])\\s*(?:"+date+"\\s*)?"+time+"$").exec(range.trim());
      if (pair) {
        const start = instant(pair[1],pair[2]), end = instant(pair[3] || pair[1],pair[4]);
        if (start !== null && end !== null && end >= start) return end;
      }
      const single = new RegExp("^"+date+"\\s+"+time+"$").exec(explicitEnd.trim());
      return single ? instant(single[1],single[2]) : null;
    }
    """#
    private static let parser = endTimeParser + "\n" + #"""
    const doc = new DOMParser().parseFromString(html, "text/html");
    if (doc.querySelector('input[type="password"], #loginForm')) return {login:true};
    const text = n => (n?.textContent || "").replace(/\s+/g, " ").trim();
    const rows = [];
    if (kind === "summary") {
      const names = ["思想成长","创新创业","文体发展","社会实践与志愿服务","工作履历与技能培训"];
      const required = ["orderNum","flag",...Array.from({length:5},(_,i)=>["credit"+i,"credit0"+i]).flat()];
      if (required.some(id=>doc.querySelectorAll("input#"+id).length !== 1)) return {};
      const order = doc.getElementById("orderNum")?.value?.split(",").filter(s => s.trim()).map(Number);
      if (!order || order.length !== 5 || [...order].sort().join() !== "1,2,3,4,5") return {};
      const ranks = doc.getElementById("flag").value.split(",").map(s=>s.trim());
      if (ranks.slice(10).some(Boolean)) return {};
      let total = 0, complete = true;
      for (const n of order) {
        const hours = doc.getElementById("credit" + (n-1)), credits = doc.getElementById("credit0" + (n-1));
        if (!hours || !credits) return {};
        const h = hours.value.trim(), c = credits.value.trim();
        if ([h,c].some(s=>s && (s.length > 128 || !/^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(s) || !Number.isFinite(Number(s))))) return {};
        let note = "学时 " + (h || "—") + " · 学分 " + (c || "—");
        const p = ranks[(n-1)*2], t = ranks[(n-1)*2+1];
        if (p && t) {
          if (!/^\d+$/.test(p) || !/^\d+$/.test(t) || Number(p) > Number(t)) return {};
          note += " · 排名 " + p + "/" + t;
        }
        if (h) total += Number(h); else complete = false;
        rows.push({title:names[n-1],note});
      }
      if (complete && Number.isFinite(total)) rows.unshift({title:"合计学时",note:total.toLocaleString("zh-CN",{maximumFractionDigits:12})});
    } else if (kind === "detail") {
      const root = doc.querySelector(".activeD_l");
      if (!root || !text(root.querySelector(".t2"))) return {};
      const note = text(root.querySelector(".djs"));
      if (note) rows.push({title:"活动介绍",note});
      for (const node of root.querySelectorAll(".li")) {
        const s = text(node);
        const m = /^(归属组织|活动分类|活动标签|组织形式|培养目标|能力指标|活动地点|报名时间|活动时间|活动院系|活动年级|学时|学分)[：:]\s*(.+)/.exec(s);
        if (m) rows.push({title:m[1],note:m[2]});
      }
    } else {
      const root = doc.querySelector(".active_2_list"); if (!root) return {};
      for (const card of root.querySelectorAll(".li")) {
        const titleNode = card.querySelector("a.ellipsis") || card.querySelector("a.more");
        if (!text(titleNode)) return {};
        let target;
        for (const link of [card.querySelector("a.more"),titleNode].filter(Boolean)) {
          const u = new URL(link.getAttribute("href") || "", "https://dekt.upc.edu.cn");
          if (u.hostname !== "dekt.upc.edu.cn" || u.username || u.password || !["","80","443"].includes(u.port) ||
              !["http:", "https:"].includes(u.protocol) || u.searchParams.getAll("actvModel.activityId").length !== 1) continue;
          const path = u.pathname, id = u.searchParams.get("actvModel.activityId");
          const ok = /^\/actvMng\/actvMngFront!jump(ActvCampView|SocialPracticeView)PageForWeb\.action$/.test(path);
          if (ok && /^[0-9]{1,20}$/.test(id || "")) {target={id,practice:path.includes("SocialPractice")};break}
        }
        if (!target) return {};
        const fields = {};
        for (const node of card.querySelectorAll("div,li,p,span")) {
          const match = /^(活动时间|结束时间|报名截止时间|报名时间|分类|地点|学时|学分)\s*[：:]\s*(.+)$/.exec(text(node));
          if (match) fields[match[1]] = match[2];
        }
        const note = Object.entries(fields).map(([k,v])=>k+"："+v).join(" · ");
        rows.push({title:text(titleNode),note,...target,end:eventEnd(fields["活动时间"] || "", fields["结束时间"] || "")});
      }
      if (!rows.length && root.querySelector("a.ellipsis,a.more,li")) return {};
    }
    const pages = /共\s*(\d+)\s*页/.exec(text(doc.body));
    return {rows,pages:pages ? Number(pages[1]) : 0};
    """#
}

struct NativeShiguangView: View {
    @ObservedObject private var session = CampusReadSession.shiguang
    @State private var tab = ActivityTab.all
    @State private var keyword = ""
    @State private var filter = ""
    @State private var kind = ActivityKind.all
    @State private var hideEnded = false
    @State private var page = 1
    @State private var pages = 0
    @State private var revision = UUID()
    @State private var rows: [ActivityRow] = []
    @State private var active: ActivityRow?
    @State private var login = false
    @State private var official = false
    @State private var busy = false
    @State private var error: String?
    private var selection: String { "\(tab)-\(filter)-\(page)-\(revision)-\(session.generation)" }
    var body: some View {
        List {
            Picker("查看", selection: $tab) {
                ForEach(ActivityTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if tab == .all {
                HStack {
                    TextField("活动关键词", text: $keyword).onSubmit { search() }
                    Button("搜索") { search() }
                }
                Picker("本页活动类型", selection: $kind) {
                    ForEach(ActivityKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("隐藏本页已结束活动", isOn: $hideEnded)
            }
            if busy || session.reconnecting { ProgressView("正在读取石光") }
            if let error = error ?? session.reconnectMessage { Text(error).foregroundStyle(.secondary) }
            let visible = rows.filter { row in
                tab != .all || ((kind == .all || row.practice == (kind == .practice)) &&
                    (!hideEnded || (row.endDate ?? .distantFuture) >= Date()))
            }
            ForEach(visible) { row in
                if row.activityID != nil { Button { active = row } label: { label(row) } }
                else { label(row) }
            }
            if visible.isEmpty && error == nil && !busy && (tab == .all || session.loggedIn) {
                Text(rows.isEmpty ? "暂无记录" : "本页没有符合筛选条件的活动")
            }
            if tab == .all || (tab == .mine && session.loggedIn) {
                HStack {
                    Button("上一页") { page -= 1 }.disabled(page == 1)
                    Spacer(); Text("第\(page)页"); Spacer()
                    Button("下一页") { page += 1 }.disabled(page >= pages)
                }.buttonStyle(.borderless)
            }
            if session.loggedIn {
                Button("退出石光", role: .destructive) { rows = []; active = nil; page = 1; session.disconnect() }
            } else { Button("登录石光") { login = true }.disabled(session.reconnecting) }
            Button("刷新") { session.retrySchoolLogin(); revision = UUID() }.disabled(session.reconnecting)
            Button { official = true } label: { Label("在学校平台报名或签到", systemImage: "person.crop.circle.badge.checkmark") }
        }
        .navigationTitle("石光").navigationBarTitleDisplayMode(.inline)
        .onChange(of: tab) { _,_ in page = 1; rows = []; pages = 0 }
        .task(id: selection) {
            await session.reuseSchoolLogin(entry: CampusServiceEntry.shiguang, verify: Self.verify, shouldVerify: Self.isBusinessPage)
            if !Task.isCancelled { await load() }
        }
        .sheet(isPresented: $login) {
            CampusServiceSignIn(session: session, entry: CampusServiceEntry.shiguang, verify: Self.verify,
                               shouldVerify: Self.isBusinessPage)
        }
        .sheet(isPresented: $official) {
            CampusSchoolPage(entry: CampusServiceEntry.shiguangList, title: "石光官方平台")
        }
        .sheet(item: $active) { item in NavigationStack { ActivityDetails(session: session, item: item) } }
    }
    static func isBusinessPage(_ url: URL) -> Bool {
        url.path != "/caslogin.jsp" && url.path != "/sysmng/login!loginByUserNoForCas.action"
    }
    static func verify(_ candidate: CampusReadSession) async throws {
        let data = try await candidate.read("/reportCardMng/reportCardMngFront!jumpReportCardFirstForWeb.action")
        _ = try await ActivityHTMLReader().decode(data, kind: "summary")
    }
    private func search() { filter = String(keyword.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)); page = 1; revision = UUID() }
    private func label(_ row: ActivityRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(row.title).foregroundStyle(.primary)
            if !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func load() async {
        rows = []; pages = 0; error = nil
        guard tab == .all || session.loggedIn else { busy = false; return }
        let key = selection
        busy = true
        defer { if key == selection && !Task.isCancelled { busy = false } }
        do {
            let path: String
            var query: [URLQueryItem] = []
            switch tab {
            case .all:
                path = "/actvMng/actvMngFront!jumpActvCampListPageForWeb.action"
                query = [.init(name:"page", value:String(page)),.init(name:"oper", value:"1")]
                if !filter.isEmpty { query.append(.init(name:"searchWord", value:filter)) }
            case .mine:
                path = "/actvMng/actvMngFront!jumpActvMyJoinListPageForWeb.action"
                query = [.init(name:"page", value:String(page))]
            case .credit: path = "/reportCardMng/reportCardMngFront!jumpReportCardFirstForWeb.action"
            }
            let data = try await session.read(path, query: query)
            let body = try await ActivityHTMLReader().decode(data, kind: tab == .credit ? "summary" : "list")
            guard !Task.isCancelled, key == selection else { return }
            guard let entries = body["rows"] as? [[String:Any]] else { throw CampusOnlineFailure.changed }
            rows = entries.enumerated().map { i, entry in
                ActivityRow(id:i,title:entry["title"] as? String ?? "",note:entry["note"] as? String ?? "",
                            activityID:entry["id"] as? String,practice:entry["practice"] as? Bool ?? false,
                            endDate:(entry["end"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            }
            pages = body["pages"] as? Int ?? 0
        } catch {
            if !Task.isCancelled && key == selection {
                if case CampusOnlineFailure.login = error, session.loggedIn { session.end() }
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ActivityDetails: View {
    let session: CampusReadSession
    let item: ActivityRow
    @State private var fields: [[String:String]]?
    @State private var error: String?
    @Environment(\.dismiss) var dismiss
    var body: some View {
        List {
            Text(item.title).font(.headline)
            if let id = item.activityID {
                let type = item.practice ? "SocialPractice" : "ActvCamp"
                if let address = URL(string: "https://dekt.upc.edu.cn/actvMng/actvMngFront!jump\(type)ViewPageForWeb.action?actvModel.activityId=\(id)") {
                    CampusBrowserLink(url: address) { Label("在校方活动页办理", systemImage: "arrow.up.forward.app") }
                }
            }
            if let fields {
                ForEach(fields.indices, id: \.self) { n in
                    VStack(alignment:.leading) { Text(fields[n]["title"] ?? "").font(.caption); Text(fields[n]["note"] ?? "") }
                }
            } else if let error { Text(error) } else { ProgressView() }
        }.navigationTitle("活动详情").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("完成") { dismiss() } }
        .task {
            guard let id = item.activityID else { return }
            let action = item.practice ? "jumpSocialPracticeViewPageForWeb" : "jumpActvCampViewPageForWeb"
            do {
                let data = try await session.read("/actvMng/actvMngFront!\(action).action", query: [.init(name:"actvModel.activityId",value:id)])
                let result = try await ActivityHTMLReader().decode(data, kind:"detail")
                guard let entries = result["rows"] as? [[String:String]] else { throw CampusOnlineFailure.changed }
                fields = entries
            } catch { self.error = error.localizedDescription }
        }
    }
}
