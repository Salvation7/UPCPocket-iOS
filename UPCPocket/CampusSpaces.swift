import Foundation
import SwiftUI

private final class CampusNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
}

enum CampusSpaceHTTP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: CampusNoRedirect(), delegateQueue: nil)
    }()

    static func query(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    static func json(_ request: URLRequest) async throws -> [String: Any] {
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw CampusSpaceError.unavailable }
        switch http.statusCode {
        case 200: break
        case 300..<400, 401, 403: throw CampusSpaceError.loginRequired
        case 429: throw CampusSpaceError.rateLimited
        default: throw CampusSpaceError.unavailable
        }
        let limit = 2 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw CampusSpaceError.invalidResponse }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw CampusSpaceError.invalidResponse }
            data.append(byte)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if response.mimeType == "text/html" { throw CampusSpaceError.loginRequired }
            throw CampusSpaceError.invalidResponse
        }
        return object
    }

}

struct NativeClassroomView: View {
    @State private var campus = UserDefaults.standard.string(forKey: "pocket.preferredCampus") == "古镇口" ? "古镇口校区" : "唐岛湾校区"
    @State private var date = Date()
    @State private var periods: Set<Int> = [1, 2]
    @State private var building = "全部"
    @State private var buildings = ["全部"]
    @State private var result: ClassroomSearchResult?
    @State private var freeOnly = true
    @State private var error: String?
    @State private var busy = false
    @State private var revision = UUID()
    @State private var task: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Picker("校区", selection: $campus) {
                    ForEach(["唐岛湾校区", "古镇口校区"], id: \.self) { Text($0) }
                }
                DatePicker("日期", selection: $date, displayedComponents: [.date])
                Picker("教学楼", selection: $building) {
                    ForEach(buildings, id: \.self) { Text($0) }
                }
            }
            Section("节次") {
                HStack {
                    preset("上午", 1...4)
                    preset("下午", 5...8)
                    preset("晚上", 9...13)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                    ForEach(1...13, id: \.self) { p in
                        Button {
                            invalidate()
                            if periods.contains(p) { periods.remove(p) } else { periods.insert(p) }
                        } label: {
                            Text("\(p)").frame(maxWidth: .infinity, minHeight: 42)
                                .background(periods.contains(p) ? Color.accentColor : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 9))
                                .foregroundStyle(periods.contains(p) ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("第 \(p) 节")
                        .accessibilityAddTraits(periods.contains(p) ? .isSelected : [])
                    }
                }
                Button { search() } label: {
                    if busy { ProgressView("正在查询") } else { Label("查询空闲教室", systemImage: "magnifyingglass") }
                }
                .disabled(periods.isEmpty || busy)
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    CampusBrowserLink(url: URL(string: "https://app.upc.edu.cn/freeclass/wap/default/all")!) {
                        Label("打开学校查询页", systemImage: "building.columns")
                    }
                }
            }
            if let result {
                Section {
                    Toggle("只看全时段空闲", isOn: $freeOnly)
                    let displayed = result.rooms.filter { !freeOnly || $0.free }
                    if displayed.isEmpty { Text("所选条件下没有符合的教室").foregroundStyle(.secondary) }
                    ForEach(displayed) { room in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(room.name).font(.headline)
                            Text([room.building, room.capacity.map { "\($0) 人" },
                                  room.free ? "全时段空闲" : "未列入空闲名单"].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("全时段空闲 \(result.rooms.filter(\.free).count) 间") }
            }
        }
        .navigationTitle("空闲教室")
        .environment(\.timeZone, CampusSpaceDate.zone)
        .onChange(of: campus) { _, _ in building = "全部"; buildings = ["全部"]; invalidate() }
        .onChange(of: date) { _, _ in invalidate() }
        .onChange(of: building) { _, _ in invalidate() }
        .onDisappear { task?.cancel() }
    }

    private func preset(_ title: String, _ range: ClosedRange<Int>) -> some View {
        Button(title) { periods = Set(range); search() }.buttonStyle(.bordered)
    }

    private func invalidate() {
        task?.cancel()
        revision = UUID()
        busy = false
        result = nil
        error = nil
    }

    private func search() {
        invalidate()
        let id = revision
        let selectedCampus = campus
        let selectedBuilding = building
        let fields = [("xq", campus), ("date", CampusSpaceDate.day(date)), ("lh", building)]
            + periods.sorted().map { ("jc[]", String($0)) }
        var request = URLRequest(url: URL(string: "https://app.upc.edu.cn/freeclass/wap/default/search-all")!)
        request.httpMethod = "POST"
        request.httpBody = Data(CampusSpaceHTTP.query(fields).utf8)
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        busy = true
        task = Task { @MainActor in
            defer { if revision == id { busy = false } }
            do {
                let root = try await CampusSpaceHTTP.json(request)
                let answer = try ClassroomSearchResult.parse(root, campus: selectedCampus, building: selectedBuilding)
                guard !Task.isCancelled, revision == id else { return }
                buildings = answer.buildings.contains(selectedBuilding) ? answer.buildings : answer.buildings + [selectedBuilding]
                result = answer
            } catch {
                if !Task.isCancelled, revision == id {
                    if case CampusSpaceError.loginRequired = error {
                        self.error = "当前网络未获学校查询服务授权，请在校园网重试或打开学校查询页。"
                    } else { self.error = error.localizedDescription }
                }
            }
        }
    }
}
