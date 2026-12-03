import SwiftUI

enum PortalPanel: String, CaseIterable {
    case catalog = "事项指南", todos = "待处理", applications = "我的在办"
}

struct PortalRow: Identifiable {
    let id: Int
    let title: String
    let note: String
    let serviceID: Int?
}

enum PortalData {
    typealias Object = [String: Any]
    static func payload(_ data: Data) throws -> Object {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let code = Int(string(root["e"])) else { throw CampusOnlineFailure.changed }
        if [10042, 100421, 30000].contains(code) { throw CampusOnlineFailure.login }
        guard code == 0 else { throw CampusOnlineFailure.unavailable }
        guard let body = root["d"] as? Object else { throw CampusOnlineFailure.changed }
        return body
    }
    static func string(_ raw: Any?) -> String {
        (raw as? String ?? (raw as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func formURL(_ raw: Any?) -> URL? {
        let text = string(raw)
        guard !text.isEmpty, text.utf8.count <= 4096, !text.contains("\\"),
              let url = URL(string: text, relativeTo: CampusServiceEntry.forms)?.absoluteURL,
              let host = CampusServiceEntry.httpsHost(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil,
              !parts.path.split(separator: "/").contains(".."),
              !parts.percentEncodedPath.contains("%") else { return nil }

        let query = parts.queryItems ?? []
        guard query.allSatisfy({ item in
            item.value.map { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } } == true
        }) else { return nil }

        let path = parts.percentEncodedPath
        let queryNames = query.map(\.name)
        switch host {
        case "service.upc.edu.cn":
            guard path.hasPrefix("/v2/"),
                  queryNames.allSatisfy({ ["id", "app_id", "appId", "form_id", "formId"].contains($0) }) else { return nil }
        case "service5.upc.edu.cn":
            guard ["/fe/taskCenter/matterApplication", "/fe/site/matterDetails"].contains(path),
                  queryNames == ["app_id"] else { return nil }
        case "ims-io.upc.edu.cn":
            guard path == "/Main/LeftMenuT.do", queryNames == ["functionCode"] else { return nil }
        default:
            return nil
        }
        return url
    }

    static func clean(_ raw: Any?) -> String {
        var value = string(raw).replacingOccurrences(of: "(?is)<(script|style)\\b[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "(?i)</?(p|br|div|li)\\b[^>]*>", with: "\n", options: .regularExpression)
        value = value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (escaped, plain) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: escaped, with: plain)
        }
        return String(value.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n").prefix(8000))
    }
    static func list(_ body: Object, panel: PortalPanel) throws -> [PortalRow] {
        guard let list = body["list"] as? [Object] else { throw CampusOnlineFailure.changed }
        return try list.enumerated().compactMap { index, row in
            if panel == .catalog {
                if ["1", "true"].contains(string(row["is_folder"]).lowercased()) { return nil }
                let name = string(row["name"])
                guard !name.isEmpty, let key = Int(string(row["id"])), key > 0 else { throw CampusOnlineFailure.changed }
                return PortalRow(id: index, title: name, note: string(row["departName"]), serviceID: key)
            }
            let fields = panel == .todos ? ["task_name", "app_name", "tag_name"] : ["thirdparty_name", "app_name", "task_name"]
            let title = fields.lazy.map { string(row[$0]) }.first { !$0.isEmpty }
            guard let title else { throw CampusOnlineFailure.changed }
            var note = ["node_name", "inst_status", "task_status", "created", "send_time"].map { string(row[$0]) }.filter { !$0.isEmpty }
            if panel == .applications, let percent = Int(string(row["percent"])), (0...100).contains(percent),
               let nodes = row["nodes"] as? [Any], !nodes.isEmpty {
                note.append("进度 \(percent)% · \(nodes.count) 个节点")
            }
            return PortalRow(id: index, title: title, note: note.joined(separator: " · "), serviceID: nil)
        }
    }
}

struct NativePortalView: View {
    @ObservedObject private var session = CampusReadSession.portal
    @State private var panel = PortalPanel.catalog
    @State private var keyword = ""
    @State private var page = 1
    @State private var refreshID = UUID()
    @State private var signIn = false
    @State private var official = false
    @State private var selected: PortalRow?
    @State private var rows: [PortalRow] = []
    @State private var total = 0
    @State private var busy = false
    @State private var error: String?
    private var selection: String { "\(panel.rawValue)-\(page)-\(session.generation)-\(refreshID)" }
    var body: some View {
        List {
            Picker("事项类型", selection: $panel) {
                ForEach(PortalPanel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if panel == .catalog {
                TextField("搜索事项或部门", text: $keyword).accessibilityIdentifier("portal.search")
            }
            if busy || session.reconnecting { ProgressView("正在读取事项") }
            if let error = error ?? (panel == .catalog ? nil : session.reconnectMessage) {
                Text(error).foregroundStyle(.secondary)
            }
            ForEach(rows.filter { panel != .catalog || keyword.isEmpty || ($0.title + $0.note).localizedCaseInsensitiveContains(keyword) }) { row in
                if row.serviceID != nil {
                    Button { selected = row } label: { rowLabel(row) }
                } else { rowLabel(row) }
            }
            if !busy && error == nil && rows.isEmpty && (panel == .catalog || session.loggedIn) { Text("暂无事项") }
            if panel != .catalog && session.loggedIn {
                HStack {
                    Button("上一页") { page -= 1 }.disabled(page <= 1)
                    Spacer()
                    Text("第\(page)页")
                    Spacer()
                    Button("下一页") { page += 1 }.disabled(page * 20 >= total)
                }.buttonStyle(.borderless)
            }
            if session.loggedIn {
                Button("退出 e 站通", role: .destructive) { selected = nil; rows = []; session.disconnect() }
            } else {
                Button("登录 e 站通") { signIn = true }.disabled(session.reconnecting)
            }
            Button("刷新") { session.retrySchoolLogin(); refreshID = UUID() }.disabled(session.reconnecting)
            Button { official = true } label: { Label("从数字石大打开 e 站通", systemImage: "arrow.up.forward.app") }
        }
        .navigationTitle("e 站通").navigationBarTitleDisplayMode(.inline)
        .onChange(of: panel) { _, _ in page = 1; rows = []; total = 0 }
        .task(id: selection) {
            if panel == .catalog {
                await session.restore(verify: Self.verify)
            } else {
                await session.reuseSchoolLogin(entry: CampusServiceEntry.portalLogin, verify: Self.verify, shouldVerify: Self.isBusinessPage)
            }
            if !Task.isCancelled { await load() }
        }
        .sheet(isPresented: $signIn) {
            Self.schoolSignIn()
        }
        .sheet(isPresented: $official) { CampusSchoolPage(entry: CampusServiceEntry.portal, title: "数字石大") }
        .sheet(item: $selected) { row in NavigationStack { PortalGuide(session: session, item: row) } }
    }
    static func schoolSignIn() -> CampusServiceSignIn {
        CampusServiceSignIn(session: .portal, entry: CampusServiceEntry.portalLogin, verify: Self.verify,
                           shouldVerify: Self.isBusinessPage)
    }

    private static func isBusinessPage(_ url: URL) -> Bool {
        url.path == "/v2/site/index" || url.path == "/v2/site/index/"
    }

    static func verify(_ candidate: CampusReadSession) async throws {
        let data = try await candidate.read("/site/message/count", referer: CampusServiceEntry.portalIndex)
        // This endpoint requires a session. Its success envelope is sufficient even when there is no unread count.
        _ = try PortalData.payload(data)
    }
    private func rowLabel(_ row: PortalRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title).foregroundStyle(.primary)
            if !row.note.isEmpty { Text(row.note).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func load() async {
        rows = []; total = 0; error = nil
        guard panel == .catalog || session.loggedIn else { busy = false; return }
        let key = selection
        busy = true
        defer { if selection == key && !Task.isCancelled { busy = false } }
        do {
            let path = panel == .catalog ? "/api/apps/list" : (panel == .todos ? "/site/my-task/todo" : "/site/process/inst-list")
            let query = panel == .catalog ? [] : [URLQueryItem(name:"p", value:String(page)), .init(name:"page_size", value:"20"), .init(name:"status", value:"1")]
            let data = try await session.read(path, query: query)
            let body = try PortalData.payload(data)
            let parsed = try PortalData.list(body, panel: panel)
            guard !Task.isCancelled, key == selection else { return }
            rows = parsed
            total = Int(PortalData.string(body["total"])) ?? parsed.count
        } catch {
            if !Task.isCancelled && key == selection {
                if case CampusOnlineFailure.login = error, session.loggedIn { session.end() }
                self.error = error.localizedDescription
            }
        }
    }
}

private struct PortalGuide: View {
    @ObservedObject var session: CampusReadSession
    let item: PortalRow
    @Environment(\.dismiss) var dismiss
    @State var values: [String] = []
    @State private var error: String?
    @State private var apply = false
    @State private var destination = CampusServiceEntry.forms
    var body: some View {
        List {
            Section {
                Text(item.title).font(.headline)
                Button { apply = true } label: { Label("前往填写校方表单", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("portal.apply")
            }
            if let error { Text(error) }
            else if values.isEmpty { ProgressView() }
            ForEach(values.indices, id: \.self) { Text(values[$0]).textSelection(.enabled) }
        }
        .navigationTitle("办事指南").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("返回") { dismiss() } }
        .sheet(isPresented: $apply) {
            // The IMS entry can redirect through CAS logout before continuing.
            CampusSchoolPage(entry: destination, title: "校方办理", item: item.title,
                             isolatesSession: CampusServiceEntry.httpsHost(destination) == "ims-io.upc.edu.cn")
        }
        .task {
            guard let id = item.serviceID else { return }
            do {
                let data = try await session.read("/api/apps/detail", query: [.init(name:"id", value:String(id)), .init(name:"userview", value:"1")])
                let guide = try PortalData.payload(data)
                guard Int(PortalData.string(guide["id"])) == id else { throw CampusOnlineFailure.changed }
                guard PortalData.string(guide["name"]) == item.title else { throw CampusOnlineFailure.changed }
                destination = PortalData.formURL(guide["url_pc"]) ?? PortalData.formURL(guide["url"]) ?? CampusServiceEntry.forms
                var fields = [item.note, PortalData.clean(guide["explain"])]
                if let forms = guide["forms"] as? [Any], !forms.isEmpty { fields.append("办理表单 · \(forms.count) 份") }
                for node in (guide["start_node"] as? [PortalData.Object] ?? []).prefix(5) {
                    let name = PortalData.clean(node["node_name"])
                    if !name.isEmpty { fields.append("起始环节 · " + name) }
                }
                for (key, title) in [("handle_place","办理地点"),("handling_times","办理时间"),("charge","费用")] {
                    let value = PortalData.clean(guide[key])
                    if !value.isEmpty { fields.append(title + " · " + value) }
                }
                for material in (guide["detailed_information"] as? [PortalData.Object] ?? []).prefix(40) {
                    if ["person", "person_tel"].contains(PortalData.string(material["field"])) { continue }
                    let value = PortalData.clean(material["value"])
                    if !value.isEmpty { fields.append([PortalData.clean(material["label"]), value].filter { !$0.isEmpty }.joined(separator:" · ")) }
                }
                values = fields.filter { !$0.isEmpty }
                if values.isEmpty { values = ["学校暂未提供办理说明。"] }
            } catch { self.error = error.localizedDescription }
        }
    }
}
