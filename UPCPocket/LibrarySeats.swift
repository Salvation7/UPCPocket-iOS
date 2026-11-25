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
    static let hosts: Set<String> = [
        "office.chaoxing.com", "passport2.chaoxing.com", "passport2-api.chaoxing.com",
        "captcha.chaoxing.com", "office-static.chaoxing.com", "passport2-static.chaoxing.com",
        "tyrzfw.chaoxing.com", "cas.upc.edu.cn", "app.upc.edu.cn", "i.chaoxing.com"
    ]
    let web: WKWebView
    @Published var problem: String?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
    }

    func open(_ url: URL) {
        problem = nil
        web.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        guard let url = navigationAction.request.url,
              url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, Self.hosts.contains(url.host?.lowercased() ?? "") else {
            decisionHandler(.cancel)
            problem = "此链接须由学校支持的浏览器打开。"
            return
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
        } else { decisionHandler(.allow) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { problem = "加载学校页面失败，请检查校园网络。" }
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
        guard let page = web.url, page.scheme == "https", page.host == "office.chaoxing.com",
              page.path.hasPrefix("/front/third/apps/\(branch.rawValue)/") else { throw CampusSpaceError.loginRequired }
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
        let value = try await web.callAsyncJavaScript(source, arguments: args, in: nil, contentWorld: .page)
        try Task.checkCancellation()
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
        guard obj["success"] as? Bool == true, let data = obj["data"] else { throw CampusSpaceError.unavailable }
        return data
    }
}

private struct OfficialSeatPage: UIViewRepresentable {
    let session: SeatPageSession
    func makeUIView(context: Context) -> WKWebView { session.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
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
            CampusBrowserLink(url: URL(string: "https://libspace.upc.edu.cn/libseat/")!) {
                Label("馆方选座与我的预约", systemImage: "person.text.rectangle")
            }
        }
    }
}

private struct SeatBrowserSheet: View {
    @ObservedObject var session: SeatPageSession
    let title: String
    let closeTitle: String
    let close: () -> Void
    var body: some View {
        NavigationStack {
            VStack {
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
                    rooms = nil
                    error = nil
                    loading = false
                    revision = UUID()
                    session.open(branch.indexURL)
                    login = true
                }
                if didSignIn {
                    Button("刷新区域") { rooms = nil; revision = UUID() }.disabled(loading)
                }
                Button("我的预约与取消（馆方）") {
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
        .task(id: revision) {
            guard didSignIn else { return }
            let id = revision
            loading = true
            error = nil
            defer { if id == revision { loading = false } }
            do {
                let items = try await SeatCatalog.rooms(session: session, branch: branch, date: date)
                if !Task.isCancelled, id == revision { rooms = items }
            } catch {
                if !Task.isCancelled, id == revision { self.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $login) {
            SeatBrowserSheet(session: session, title: "学校登录", closeTitle: "返回查询") {
                login = false
                rooms = nil
                didSignIn = true
                revision = UUID()
            }
        }
        .sheet(isPresented: $records, onDismiss: { rooms = nil; revision = UUID() }) {
            SeatBrowserSheet(session: session, title: "馆方预约记录", closeTitle: "返回") { records = false }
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
                let scale = min((proxy.size.width - 12) / bounds.width, (proxy.size.height - 12) / bounds.height)
                let offset = CGPoint(x: (proxy.size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                                     y: (proxy.size.height - bounds.height * scale) / 2 - bounds.minY * scale)
                Canvas { context, _ in
                    for seat in seats where !hidden.contains(seat.id) {
                        var local = context
                        local.translateBy(x: offset.x + seat.frame.midX * scale, y: offset.y + seat.frame.midY * scale)
                        local.rotate(by: .degrees(seat.rotation))
                        let width = seat.frame.width * scale
                        let height = seat.frame.height * scale
                        let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
                        local.fill(Path(roundedRect: rect, cornerRadius: min(width, height) * 0.14),
                                   with: .color(blocked.contains(seat.id) ? .gray : .green))
                        if width >= 22, height >= 13 {
                            local.draw(Text(verbatim: seat.id).font(.system(size: min(12, height * 0.55))).foregroundColor(.black), at: .zero)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { point in
                    guard scale > 0 else { return }
                    let x = (point.x - offset.x) / scale
                    let y = (point.y - offset.y) / scale
                    if let seat = seats.last(where: { seat in
                        guard !hidden.contains(seat.id) else { return false }
                        let dx = x - seat.frame.midX
                        let dy = y - seat.frame.midY
                        let radians = seat.rotation * .pi / 180
                        return abs(dx * cos(radians) + dy * sin(radians)) <= seat.frame.width / 2 &&
                            abs(dy * cos(radians) - dx * sin(radians)) <= seat.frame.height / 2
                    }), !blocked.contains(seat.id) { choose(seat.id) }
                }
                .accessibilityLabel("座位分布图，可切换到列表逐座选择")
            }.frame(height: 290)
        }
    }
}
