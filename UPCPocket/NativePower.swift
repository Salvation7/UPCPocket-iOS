import SwiftUI
import Foundation
import WebKit
import UIKit

private struct ElectricityReading: Codable {
    let room: String
    let building: String
    let amount: String
    let date: Date
}

private struct PowerInput: Codable {
    var building: String
    var room: String

    var isEmpty: Bool { building.isEmpty && room.isEmpty }
}

private let tangdaowanPowerPage = URL(string: "http://dfcz.upc.edu.cn/ShiYou/Default.aspx")!

struct NativePowerView: View {
    @AppStorage("pocket.preferredCampus") private var preferred = "唐岛湾"
    @AppStorage("power.lastReading") private var stored = Data()
    @AppStorage("power.lastInput") private var storedInput = Data()
    @State private var campus = ""
    @State private var building = ""
    @State private var room = ""
    @State private var hydrated = false
    @StateObject private var store = PowerStore()

    private var savedReading: ElectricityReading? {
        try? JSONDecoder().decode(ElectricityReading.self, from: stored)
    }

    var body: some View {
        Group {
            if campus == "古镇口" {
                VStack(spacing: 0) {
                    campusPicker.padding(.horizontal, 20).padding(.vertical, 10)
                    GuzhenkouPowerView()
                }
            } else {
                List {
                    campusPicker
                    tangdaowanSection
                }
            }
        }
        .navigationTitle("宿舍电费")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    PowerRechargeView(campus: campus == "古镇口" ? "古镇口" : "唐岛湾")
                } label: {
                    Text("电费充值")
                }
                .accessibilityIdentifier("power.recharge")
            }
        }
        .onAppear {
            if campus.isEmpty { campus = preferred == "古镇口" ? preferred : "唐岛湾" }
            hydrate()
            if let saved = savedReading {
                PocketWidgetBridge.publishPower(amount: saved.amount, updatedAt: saved.date)
            }
        }
        .task(id: campus) {
            guard campus == "唐岛湾", store.buildings.isEmpty, !store.loadingBuildings else { return }
            await store.loadBuildings()
        }
    }

    private var campusPicker: some View {
        Picker("校区", selection: $campus) {
            Text("唐岛湾").tag("唐岛湾")
            Text("古镇口").tag("古镇口")
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var tangdaowanSection: some View {
        Section {
            Picker("楼号", selection: $building) {
                if store.buildings.isEmpty { Text("尚未加载楼号").tag("") }
                ForEach(store.buildings, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .disabled(store.buildings.isEmpty || store.working)
            .onChange(of: store.buildings) { _, items in
                if building.isEmpty, let first = items.first { building = first }
            }
            if store.loadingBuildings {
                HStack(spacing: 8) { ProgressView(); Text("正在加载楼号…").foregroundStyle(.secondary) }
                    .font(.footnote)
            }
            if let error = store.buildingsError {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
            if store.buildings.isEmpty && !store.loadingBuildings {
                Button("重新加载楼号") { Task { await store.loadBuildings(reportFailure: true) } }
                    .font(.footnote)
                    .disabled(store.working)
            }
            if !store.buildings.isEmpty, !building.isEmpty, !store.buildings.contains(building) {
                Text("上次保存的楼号不在学校当前列表里，请重新选择。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            TextField("本人房间号", text: $room)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(store.working)
            Button {
                runQuery()
            } label: {
                if store.working {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text("查询剩余电量").frame(maxWidth: .infinity)
                }
            }
            .disabled(store.working || building.isEmpty || trimmedRoom.isEmpty)
        } header: {
            Text("唐岛湾")
        } footer: {
            Text("按楼号和房间号查询剩余电量。")
        }

        let showSchoolLink = store.message?.contains("微信") == true || store.buildingsError?.contains("微信") == true
        if store.message != nil || showSchoolLink {
            Section {
                if let queryMessage = store.message {
                    Text(queryMessage).font(.footnote).foregroundStyle(.secondary)
                }
                if showSchoolLink {
                    ShareLink(item: tangdaowanPowerPage) {
                        Label("分享学校电费查询链接", systemImage: "square.and.arrow.up")
                    }
                    .font(.footnote)
                }
            }
        }

        if !store.candidates.isEmpty {
            Section("该房间号对应多个房间，请选择") {
                ForEach(Array(store.candidates.enumerated()), id: \.offset) { _, candidate in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.room).font(.headline)
                        Text("\(candidate.building) · 编号 \(candidate.systemNo)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("选择") {
                            room = candidate.room
                            store.candidates = []
                            store.message = nil
                        }
                    }
                }
            }
        }

        if let saved = savedReading, saved.building == building, saved.room == room {
            Section {
                LabeledContent("\(saved.building) · \(saved.room)", value: saved.amount)
                    .font(.headline)
                Text("读取于 \(saved.date.formatted())").font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text(store.working ? "更新中 · 保留上次结果" : "上次查询")
            }
        }

        Section {
            Button("清除记录", role: .destructive) { clear() }
                .disabled(store.working)
        } footer: {
            Text("清除后，本机的楼号、房间号、电量记录和桌面组件电量都会撤下。")
        }
        .onChange(of: building) { _, _ in inputChanged() }
        .onChange(of: room) { _, _ in inputChanged() }
    }

    private var trimmedRoom: String {
        room.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func hydrate() {
        guard !hydrated else { return }
        hydrated = true
        if let input = try? JSONDecoder().decode(PowerInput.self, from: storedInput), !input.isEmpty {
            building = input.building
            room = input.room
            return
        }
        if let saved = savedReading {
            building = saved.building
            room = saved.room
        }
    }

    private func persistInput() {
        if let data = try? JSONEncoder().encode(PowerInput(building: building, room: room)) {
            storedInput = data
        }
    }

    /// 输入一变就保存并作废旧结果，避免旧房间的电量被当成新输入的结果。
    private func inputChanged() {
        persistInput()
        store.message = nil
        store.candidates = []
    }

    private func runQuery() {
        let selected = building
        let target = trimmedRoom
        guard !selected.isEmpty, !target.isEmpty else { return }
        persistInput()
        store.message = nil
        store.candidates = []
        Task { @MainActor in
            do {
                let outcome = try await store.query(building: selected, room: target)
                // 查询期间用户改过输入时，丢弃过期结果。
                guard building == selected, trimmedRoom == target else { return }
                switch outcome {
                case .success(let amount, let hitRoom):
                    let value = ElectricityReading(room: hitRoom,
                                                   building: selected,
                                                   amount: amount,
                                                   date: Date())
                    if let data = try? JSONEncoder().encode(value) {
                        stored = data
                        PocketWidgetBridge.publishPower(amount: value.amount, updatedAt: value.date)
                    }
                case .ambiguous(let candidates):
                    store.candidates = candidates
                }
            } catch {
                guard building == selected, trimmedRoom == target else { return }
                store.message = error.localizedDescription
            }
        }
    }

    private func clear() {
        building = ""
        room = ""
        stored = Data()
        storedInput = Data()
        store.message = nil
        store.candidates = []
        PocketWidgetBridge.publishPower(amount: nil)
    }
}

private struct PowerRechargeView: View {
    let campus: String
    @Environment(\.openURL) private var openURL
    @State private var wechatUnavailable = false
    private static let support = URL(string: "https://hqc.upc.edu.cn/22198/list.htm")!

    var body: some View {
        List {
            Section(campus + "售电") {
                Text("在微信打开「中国石油大学（华东）」企业号，依次进入「后勤服务 → 微服务 → \(campus)售电」，核对宿舍后在校方页面缴费。")
                    .accessibilityIdentifier("power.recharge.instructions")
                Button {
                    openURL(URL(string: "weixin://")!) { wechatUnavailable = !$0 }
                } label: {
                    Label("打开微信", systemImage: "arrow.up.right.square")
                }
                .accessibilityIdentifier("power.recharge.wechat")
                if wechatUnavailable {
                    Text("未能打开微信，请从手机桌面打开。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                CampusBrowserLink(url: Self.support) {
                    Label("查看学校后勤服务电话", systemImage: "phone")
                }
            } footer: {
                Text("具体充值渠道以公寓一楼用电公示或宿管说明为准。")
            }
        }
        .navigationTitle("电费充值")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GuzhenkouPowerView: View {
    private static let powerPage = URL(string: CampusWebPage.guzhenkouPower.address)!
    private static let webVPN = URL(string: "https://webvpn.upc.edu.cn/users/sign_in")!

    @State private var website = WKWebsiteDataStore.nonPersistent()
    @State private var viaWebVPN = false
    @State private var loading = true
    @State private var failure: String?
    @State private var loadID = UUID()

    var body: some View {
        let entry = viaWebVPN ? Self.webVPN : Self.powerPage
        VStack(spacing: 0) {
            HStack {
                Text(viaWebVPN ? "学校 WebVPN" : "古镇口电费")
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("power.guzhenkou.page")
                Spacer()
                Button("重新加载", systemImage: "arrow.clockwise") { reload(viaWebVPN: viaWebVPN) }
                    .labelStyle(.iconOnly)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            if viaWebVPN {
                HStack {
                    Text("登录后，在资源访问框粘贴电费网址。也可以输入 gzkdf.upc.edu.cn。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("复制网址") { UIPasteboard.general.string = Self.powerPage.absoluteString }
                        .font(.footnote)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            ZStack {
                CampusSchoolBrowser(
                    entry: entry, hosts: Set(entry.host.map { [$0] } ?? []), website: website,
                    signInHosts: viaWebVPN ? CampusServiceEntry.signInHosts : []
                ) { _ in
                    loading = false
                    failure = nil
                } onError: { message in
                    loading = false
                    failure = message
                }
                .id(loadID)
                .opacity(failure == nil ? 1 : 0)
                if loading {
                    ProgressView("正在打开学校网页")
                        .padding()
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
                if let failure {
                    VStack(spacing: 12) {
                        Text(failure).font(.footnote).foregroundStyle(.secondary)
                        if !viaWebVPN {
                            Button("通过学校 WebVPN 打开") { reload(viaWebVPN: true) }
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(24)
                }
            }
            if viaWebVPN {
                Button("返回电费网页") { reload(viaWebVPN: false) }
                    .font(.footnote)
                    .padding(8)
            }
        }
    }

    private func reload(viaWebVPN: Bool) {
        self.viaWebVPN = viaWebVPN
        loading = true
        failure = nil
        loadID = UUID()
    }
}

private enum PowerQueryError: LocalizedError {
    case authRequired
    case redirected
    case unavailable
    case connection
    case oversized

    var errorDescription: String? {
        switch self {
        case .authRequired: return "学校电费页面要求先完成微信授权，当前无法直接查询。"
        case .redirected: return "电费查询被要求跳转，请稍后重试。"
        case .unavailable: return "电费查询暂时不可用，请稍后重试。"
        case .connection: return "无法连接电费查询系统，请检查网络后重试。"
        case .oversized: return "电费页面响应过大，请稍后重试。"
        }
    }
}

private enum PowerQueryOutcome {
    case success(amount: String, room: String)
    case ambiguous([NativePowerProtocol.Candidate])
}

private final class PowerRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
private final class PowerStore: ObservableObject {
    @Published private(set) var buildings: [String] = []
    @Published private(set) var loadingBuildings = false
    @Published private(set) var buildingsError: String?
    @Published private(set) var working = false
    @Published var message: String?
    @Published var candidates: [NativePowerProtocol.Candidate] = []

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        session = URLSession(configuration: config, delegate: PowerRedirectBlocker(), delegateQueue: nil)
    }

    func loadBuildings(reportFailure: Bool = false) async {
        guard !loadingBuildings else { return }
        loadingBuildings = true
        buildingsError = nil
        defer { loadingBuildings = false }
        do {
            let html = try await fetch(pageRequest(), step: .page)
            buildings = try NativePowerProtocol.parseForm(html).buildings
        } catch {
            if reportFailure, !Task.isCancelled { buildingsError = userText(for: error) }
        }
    }

    /// 只发两次请求：取页面表单，再提交查询表单。没有充值、缴费记录或批量遍历。
    /// 一次查询结束就丢弃页面附带的会话状态，不后台保活。
    func query(building: String, room: String) async throws -> PowerQueryOutcome {
        guard !working else { throw PowerQueryError.unavailable }
        working = true
        defer { working = false }
        let target = room.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !building.isEmpty, !target.isEmpty else { throw PowerQueryError.unavailable }
        let form = try NativePowerProtocol.parseForm(await fetch(pageRequest(), step: .page))
        buildings = form.buildings
        guard form.buildings.contains(building) else {
            throw PowerPageError.formatChanged("学校页面没有该楼号，请重新选择。")
        }
        var post = URLRequest(url: URL(string: NativePowerProtocol.host + NativePowerProtocol.pagePath)!)
        post.httpMethod = "POST"
        post.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        post.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        post.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data(NativePowerProtocol.formBody(form, building: building, room: target).utf8)
        let html = try await fetch(post, step: .submit)
        let outcome = try NativePowerProtocol.parseResult(html, requestedRoom: target)
        switch outcome {
        case .success(let reading):
            return .success(amount: reading.kwhText + "度",
                            room: reading.room.isEmpty ? target : reading.room)
        case .ambiguous(let list):
            return .ambiguous(list)
        }
    }

    private enum Step { case page, submit }

    private func pageRequest() -> URLRequest {
        var request = URLRequest(url: NativePowerProtocol.pageURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        return request
    }

    private func fetch(_ request: URLRequest, step: Step) async throws -> String {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            if let http = response as? HTTPURLResponse {
                if (300..<400).contains(http.statusCode) {
                    throw step == .page ? PowerQueryError.authRequired : PowerQueryError.redirected
                }
                guard http.statusCode == 200 else { throw PowerQueryError.unavailable }
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < NativePowerProtocol.byteLimit else { throw PowerQueryError.oversized }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let html = String(data: data, encoding: .utf8) else {
                throw PowerPageError.formatChanged("学校电费页面返回了无法识别的编码。")
            }
            return html
        } catch let error as URLError where error.code == .redirectToNonExistentLocation || error.code == .cancelled {
            throw step == .page ? PowerQueryError.authRequired : PowerQueryError.redirected
        } catch let queryError as PowerQueryError {
            throw queryError
        } catch let pageError as PowerPageError {
            throw pageError
        } catch {
            throw PowerQueryError.connection
        }
    }

    private func userText(for error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription { return text }
        return "无法连接电费查询系统，请检查网络后重试。"
    }
}
