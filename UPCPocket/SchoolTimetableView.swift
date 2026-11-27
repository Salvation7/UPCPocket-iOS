import SwiftUI
import WebKit

private enum TimetableDisplayDate {
    static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = SchoolTimetableProtocol.calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

struct TimetableTodaySummary: View {
    @ObservedObject var store: SchoolTimetableStore

    var body: some View {
        TimelineView(.everyMinute) { context in
            let date = SchoolTimetableProtocol.calendar.startOfDay(for: context.date)
            let saved = store.cache?.weeks.filter { $0.dates.contains(date) }
            let currentID = store.cache?.index.current
            let week = saved?.first { $0.term.id == currentID } ?? saved?.first
            VStack(alignment: .leading, spacing: 6) {
                if let week {
                    let meetings = week.meetings.filter { $0.day == date }
                    if meetings.isEmpty { Text("今天没有课程") }
                    ForEach(meetings) { meeting in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meeting.name).fontWeight(.semibold)
                            Text([meeting.periodLabel, meeting.time, meeting.room].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(store.authenticated ? "本机还没有今天的课表，请同步对应教学周。" : "登录学校课表后，在这里查看今天的课程。")
                }
            }
            .font(.subheadline)
        }
    }
}

struct SchoolTimetableView: View {
    @EnvironmentObject private var tasks: PocketTaskStore
    @AppStorage("pocket.todoPlacement") private var placement = "课表"
    @ObservedObject var store: SchoolTimetableStore
    @State private var detail: SchoolClassMeeting?
    @State private var confirmLogout = false
    @Binding var grid: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("课表").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if store.authenticated {
                        Menu {
                            Button("刷新课表", systemImage: "arrow.clockwise") { store.refresh() }
                            Button("退出课表账号", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmLogout = true }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("课表操作")
                    }
                }
                if placement == "课表" { PocketTaskSummary(store: tasks) }
                if store.authenticated {
                    if let index = store.cache?.index, let term = store.selectedTerm {
                        Picker("学期", selection: Binding(get: { term }, set: { store.select($0, week: index.initialWeek(for: $0)) })) {
                            ForEach(index.terms) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu)
                        HStack {
                            Button { store.select(term, week: store.selectedWeek - 1) } label: {
                                Image(systemName: "chevron.left").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("上一周").disabled(store.selectedWeek == 1)
                            Spacer()
                            Picker("教学周", selection: Binding(get: { store.selectedWeek }, set: { store.select(term, week: $0) })) {
                                ForEach(1...term.weeks, id: \.self) { Text("第\($0)周").tag($0) }
                            }
                            .pickerStyle(.menu)
                            Spacer()
                            Button { store.select(term, week: store.selectedWeek + 1) } label: {
                                Image(systemName: "chevron.right").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("下一周").disabled(store.selectedWeek == term.weeks)
                        }
                        .background(CampusColors.card, in: RoundedRectangle(cornerRadius: 14))
                    }
                    if let week = store.displayed {
                        Text("上次同步 \(TimetableDisplayDate.format(week.fetchedAt, "M月d日 HH:mm"))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if week.meetings.isEmpty {
                            ContentUnavailableView("本周没有课程", systemImage: "calendar")
                        } else {
                            Picker("显示方式", selection: $grid) {
                                Text("日程").tag(false)
                                Text("周视图").tag(true)
                            }.pickerStyle(.segmented)
                            if grid {
                                TimetableWeekGrid(week: week) { detail = $0 }
                            } else {
                                ForEach(week.dates, id: \.self) { date in
                                    let items = week.meetings.filter { $0.day == date }
                                    if !items.isEmpty {
                                        Text(TimetableDisplayDate.format(date, "M月d日 EEEE"))
                                            .font(.headline).accessibilityAddTraits(.isHeader)
                                        ForEach(items) { item in meetingButton(item) }
                                    }
                                }
                            }
                        }
                    } else if !store.busy {
                        Text("本机还没有这一周的课表。").foregroundStyle(.secondary)
                    }
                    if !store.busy {
                        Button("刷新课表", systemImage: "arrow.clockwise") { store.refresh() }
                            .buttonStyle(.bordered)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("学校课表", systemImage: "calendar").font(.headline)
                        Text("使用统一身份认证登录，按教学周同步课程。已同步的课表可离线查看。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("登录学校课表") { store.beginLogin() }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("timetable.connect")
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading).campusCard()
                }
                if store.busy { ProgressView("正在同步课表") }
                if let message = store.message, store.loginID == nil {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20).frame(maxWidth: 800)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: Binding(get: { store.loginID != nil }, set: { shown in
            if !shown, let id = store.loginID { store.cancelLogin(id) }
        })) {
            if let id = store.loginID { TimetableLoginSheet(store: store, id: id).id(id) }
        }
        .sheet(item: $detail) { item in
            NavigationStack {
                List {
                    Section {
                        Text(item.name).font(.title2.bold())
                        LabeledContent("日期", value: TimetableDisplayDate.format(item.day, "M月d日 EEEE"))
                        LabeledContent("节次", value: item.periodLabel)
                        LabeledContent("时间", value: item.time ?? "待确认")
                        LabeledContent("教学周", value: item.weekLabel)
                        if let room = item.room { NavigationLink { CampusMapView(query: room) } label: { LabeledContent("地点", value: room) } }
                        if let teacher = item.teacher { LabeledContent("教师", value: teacher) }
                        if let type = item.courseType { LabeledContent("课程类型", value: type) }
                        if let credit = item.credit { LabeledContent("学分", value: credit) }
                    }
                }.navigationTitle("课程详情").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { detail = nil } }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("退出并清除本机已同步的课表？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出并清除", role: .destructive) { store.logout() }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: store.cache?.sessionID) { _, _ in detail = nil }
    }

    private func meetingButton(_ item: SchoolClassMeeting) -> some View {
        Button { detail = item } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline).foregroundStyle(.primary)
                    Text([item.periodLabel, item.time ?? "时间待确认", item.room].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).campusCard()
        }.buttonStyle(.plain)
    }
}

// Each day's overlapping meetings occupy parallel lanes and keep their full
// period span. Scrolling preserves a usable tap target in narrow split views.
private struct TimetableWeekGrid: View {
    let week: SchoolClassWeek
    let open: (SchoolClassMeeting) -> Void
    @ScaledMetric(relativeTo: .caption) private var row: CGFloat = 44
    @ScaledMetric(relativeTo: .caption) private var laneWidth: CGFloat = 68

    private func lanes(_ date: Date) -> [[SchoolClassMeeting]] {
        var result: [[SchoolClassMeeting]] = []
        for item in week.meetings where item.day == date {
            if let lane = result.firstIndex(where: { ($0.last?.last ?? 0) < item.first }) {
                result[lane].append(item)
            } else { result.append([item]) }
        }
        return result.isEmpty ? [[]] : result
    }

    var body: some View {
        let count = max(12, week.meetings.map(\.last).max() ?? 0)
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 4) {
                VStack(spacing: 0) {
                    Text("节").frame(height: row)
                    ForEach(1...count, id: \.self) { Text(String($0)).frame(height: row) }
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(week.dates, id: \.self) { date in
                    let lanes = self.lanes(date)
                    VStack(spacing: 0) {
                        Text(TimetableDisplayDate.format(date, "E\nM/d")).multilineTextAlignment(.center)
                            .font(.caption).frame(height: row)
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                ForEach(1...count, id: \.self) { _ in
                                    Rectangle().fill(CampusColors.card)
                                        .overlay(alignment: .top) { Divider() }.frame(height: row)
                                }
                            }
                            ForEach(Array(lanes.enumerated()), id: \.offset) { slot, values in
                                ForEach(values) { item in
                                    Button { open(item) } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.name).fontWeight(.semibold)
                                            if let room = item.room { Text(room).foregroundStyle(.secondary) }
                                        }
                                        .font(.caption2).padding(4)
                                        .frame(width: laneWidth - 2, height: row * CGFloat(item.last - item.first + 1) - 2, alignment: .topLeading)
                                        .clipped().background(CampusColors.badge, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain).accessibilityLabel("\(item.name)，\(item.periodLabel)，\(item.room ?? "")")
                                    .offset(x: CGFloat(slot) * laneWidth, y: CGFloat(item.first - 1) * row)
                                }
                            }
                        }
                        .frame(width: CGFloat(lanes.count) * laneWidth, height: CGFloat(count) * row)
                    }
                }
            }
        }
    }
}

struct TimetableLoginSheet: View {
    @ObservedObject var store: SchoolTimetableStore
    let id: UUID
    @State private var website = CampusIdentity.website
    @State private var webError: String?
    @State private var browserID = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let message = store.message ?? webError {
                    Text(message).font(.callout).padding(8)
                }
                if store.busy { ProgressView("验证课表会话").padding(6) }
                TimetableSchoolBrowser(website: website, complete: verify, failure: { webError = $0 }).id(browserID)
            }
            .navigationTitle("学校统一身份认证").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { store.cancelLogin(id) } }
                ToolbarItem(placement: .confirmationAction) { Button("完成登录", action: verify).disabled(store.busy) }
                ToolbarItem(placement: .bottomBar) {
                    Button("重新加载", systemImage: "arrow.clockwise") { webError = nil; browserID = UUID() }
                        .disabled(store.busy)
                }
            }
        }
    }

    private func verify() {
        website.httpCookieStore.getAllCookies { cookies in
            Task { @MainActor in store.verify(cookies, login: id) }
        }
    }
}

private struct TimetableSchoolBrowser: UIViewRepresentable {
    let website: WKWebsiteDataStore
    let complete: () -> Void
    let failure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete, failure: failure) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = website
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.load(URLRequest(url: SchoolTimetableEndpoint.login))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let complete: () -> Void
        let failure: (String) -> Void
        init(complete: @escaping () -> Void, failure: @escaping (String) -> Void) {
            self.complete = complete
            self.failure = failure
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.request.url.map(SchoolTimetableEndpoint.allowsDocument) == true else {
                decisionHandler(.cancel)
                if navigationAction.targetFrame?.isMainFrame != false { failure("这个页面不在学校课表登录范围内。") }
                return
            }
            if navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                if navigationAction.request.httpMethod == "GET" { webView.load(navigationAction.request) }
            } else {
                decisionHandler(.allow)
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            decisionHandler(navigationResponse.canShowMIMEType && navigationResponse.response.url.map(SchoolTimetableEndpoint.allowsDocument) == true ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url, SchoolTimetableEndpoint.allowsDocument(url), url.host == "app.upc.edu.cn",
                  url.path.hasPrefix("/site/weekschedule/") || url.path.hasPrefix("/timetable/wap/default/") else { return }
            complete()
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failure("无法打开学校登录页，请检查网络后重新打开。") }
        }
    }
}
