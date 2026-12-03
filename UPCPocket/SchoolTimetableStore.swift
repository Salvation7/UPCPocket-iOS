import SwiftUI
import Security
import WebKit

// Only timetable business cookies reach the native timetable client.
private struct TimetableCookie: Codable {
    let name: String
    let value: String
    let path: String
    let expires: Date?

    init?(_ cookie: HTTPCookie) {
        let domain = cookie.domain.lowercased()
        guard domain == "app.upc.edu.cn" || domain == ".app.upc.edu.cn",
              cookie.name.range(of: #"^[!#$%&'*+.^_`|~A-Za-z0-9-]+$"#, options: .regularExpression) != nil,
              cookie.path.hasPrefix("/"), cookie.value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 })
        else { return nil }
        name = cookie.name
        value = cookie.value
        path = cookie.path
        expires = cookie.expiresDate
        guard matches(path: SchoolTimetableEndpoint.index.path) || matches(path: SchoolTimetableEndpoint.week.path) else { return nil }
    }

    func matches(path target: String) -> Bool {
        target == path || target.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }
}

private struct TimetableSession: Codable {
    let id: UUID
    var cookies: [TimetableCookie]

    func header(for url: URL) -> String? {
        let pairs = cookies.filter { $0.matches(path: url.path) && ($0.expires ?? .distantFuture) > Date() }
            .sorted { $0.path.count > $1.path.count }.map { "\($0.name)=\($0.value)" }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }
}

private enum TimetableVault {
    static let activeKey = "timetable.activeSession.v1"
    static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "UPCPocket.timetable.v1",
         kSecAttrAccount as String: id.uuidString]
    }

    static func read(_ id: UUID) throws -> TimetableSession {
        var query = Self.query(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let session = try? JSONDecoder().decode(TimetableSession.self, from: data), session.id == id
        else { throw TimetableFailure.storage }
        return session
    }

    static func save(_ session: TimetableSession) throws {
        let query = Self.query(session.id)
        let data = try JSONEncoder().encode(session)
        let attrs = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw TimetableFailure.storage }
        } else if status != errSecSuccess { throw TimetableFailure.storage }
    }

    static func file(_ id: UUID) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = support.appendingPathComponent("Timetable", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir.appendingPathComponent(id.uuidString + ".json")
    }

    static func save(_ cache: SchoolTimetableCache) throws {
        try JSONEncoder().encode(cache).write(to: file(cache.sessionID), options: [.atomic, .completeFileProtection])
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        let file = try Self.file(id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TimetableFailure.storage }
    }
}

private final class TimetableRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
}

private final class TimetableTransport {
    private let client: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        client = URLSession(configuration: config, delegate: TimetableRedirectBlocker(), delegateQueue: nil)
    }

    func close() { client.invalidateAndCancel() }

    func fetch(_ session: TimetableSession, term: SchoolTerm? = nil, week: Int = 1) async throws -> (Data, TimetableSession) {
        let url = term == nil ? SchoolTimetableEndpoint.index : SchoolTimetableEndpoint.week
        guard let header = session.header(for: url) else { throw TimetableFailure.authentication }
        var request = URLRequest(url: url)
        request.setValue(header, forHTTPHeaderField: "Cookie")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(SchoolTimetableEndpoint.page.absoluteString, forHTTPHeaderField: "Referer")
        if let term {
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let year = term.id.year.addingPercentEncoding(withAllowedCharacters: unreserved),
                  let semester = term.id.term.addingPercentEncoding(withAllowedCharacters: unreserved) else { throw TimetableFailure.schema }
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("year=\(year)&term=\(semester)&week=\(week)&type=2".utf8)
        }
        let (stream, response) = try await client.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw TimetableFailure.service }
        switch http.statusCode {
        case 200: break
        case 307, 308: throw TimetableFailure.service
        case 300..<400, 401: throw TimetableFailure.authentication
        default: throw TimetableFailure.service
        }
        guard response.expectedContentLength <= Int64(SchoolTimetableProtocol.maxBytes) else { throw TimetableFailure.schema }
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < SchoolTimetableProtocol.maxBytes else { throw TimetableFailure.schema }
            bytes.append(byte)
        }
        var updated = session
        if let headers = http.allHeaderFields as? [String: String] {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url).compactMap(TimetableCookie.init) {
                updated.cookies.removeAll { $0.name == cookie.name && $0.path == cookie.path }
                if (cookie.expires ?? .distantFuture) > Date() { updated.cookies.append(cookie) }
            }
        }
        return (bytes, updated)
    }
}

@MainActor
final class SchoolTimetableStore: ObservableObject {
    @Published private(set) var cache: SchoolTimetableCache?
    @Published private(set) var selectedTerm: SchoolTerm?
    @Published private(set) var selectedWeek = 1
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var loginID: UUID?
    private var session: TimetableSession?
    private var transport = TimetableTransport()
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private var attemptedSchoolLogin: UUID?
    var authenticated: Bool { session != nil }
    var displayed: SchoolClassWeek? { selectedTerm.flatMap { cache?.week(for: $0, number: selectedWeek) } }

    init() {
        guard let value = UserDefaults.standard.string(forKey: TimetableVault.activeKey), let id = UUID(uuidString: value) else { return }
        do {
            session = try TimetableVault.read(id)
            let saved = try SchoolTimetableCache.restore(Data(contentsOf: TimetableVault.file(id)), for: id)
            apply(saved, keepSelection: false)
        } catch { message = TimetableFailure.storage.localizedDescription }
    }

    private func apply(_ saved: SchoolTimetableCache, keepSelection: Bool) {
        let previous = selectedTerm
        cache = saved
        if keepSelection, let previous, saved.index.terms.contains(previous), (1...previous.weeks).contains(selectedWeek) { return }
        selectedTerm = saved.index.terms.first { $0.id == saved.index.current } ?? saved.index.terms.first
        selectedWeek = selectedTerm.map(saved.index.initialWeek(for:)) ?? 1
    }

    func logout(allowSchoolReconnect: Bool = false) {
        job?.cancel()
        if !allowSchoolReconnect { attemptedSchoolLogin = CampusIdentity.shared.login }
        generation = UUID()
        transport.close()
        transport = TimetableTransport()
        let id = session?.id ?? UserDefaults.standard.string(forKey: TimetableVault.activeKey).flatMap(UUID.init(uuidString:))
        UserDefaults.standard.removeObject(forKey: TimetableVault.activeKey)
        session = nil
        loginID = nil
        cache = nil
        selectedTerm = nil
        selectedWeek = 1
        busy = false
        message = nil
        if let id {
            do { try TimetableVault.remove(id) }
            catch { message = "已退出。请解锁设备后检查本机存储。" }
        }
    }

    func beginLogin() {
        guard loginID == nil else { return }
        job?.cancel()
        generation = UUID()
        busy = false
        message = nil
        loginID = UUID()
    }

    func cancelLogin(_ id: UUID) {
        guard loginID == id else { return }
        job?.cancel()
        generation = UUID()
        loginID = nil
        busy = false
        message = nil
    }

    func verify(_ cookies: [HTTPCookie], login id: UUID, website: WKWebsiteDataStore) {
        guard id == loginID, !busy, website === CampusIdentity.website else { return }
        let new = TimetableSession(id: id, cookies: cookies.compactMap(TimetableCookie.init))
        guard new.header(for: SchoolTimetableEndpoint.index) != nil else {
            message = "请先完成学校认证，再点「完成登录」。"
            return
        }
        run {
            try await self.establish(new, website: website, interactive: true)
        }
    }

    func reuseSchoolLogin() {
        guard !authenticated, !busy, loginID == nil, let login = CampusIdentity.shared.login,
              attemptedSchoolLogin != login else { return }
        attemptedSchoolLogin = login
        let website = CampusIdentity.website
        run {
            do {
                let new: TimetableSession = try await CampusSilentSignIn.read(entry: SchoolTimetableEndpoint.login,
                    host: "app.upc.edu.cn", website: website) { _, url in
                    guard SchoolTimetableEndpoint.isSchedulePage(url) else { return nil }
                    let cookies = await website.httpCookieStore.allCookies()
                    let session = TimetableSession(id: UUID(), cookies: cookies.compactMap(TimetableCookie.init))
                    return session.header(for: SchoolTimetableEndpoint.index) == nil ? nil : session
                }
                try await self.establish(new, website: website, interactive: false)
                self.attemptedSchoolLogin = nil
            } catch CampusOnlineFailure.login {
                throw TimetableFailure.authentication
            }
        }
    }

    private func establish(_ next: TimetableSession, website: WKWebsiteDataStore, interactive: Bool) async throws {
        let (data, updated) = try await transport.fetch(next)
        let index = try SchoolTimetableProtocol.parseIndex(data)
        try Task.checkCancellation()
        if interactive && loginID != next.id { return }
        guard website === CampusIdentity.website else { return }
        let saved = SchoolTimetableCache(sessionID: next.id, index: index)
        do {
            try TimetableVault.save(saved)
            try TimetableVault.save(updated)
        } catch {
            try? TimetableVault.remove(next.id)
            throw TimetableFailure.storage
        }
        let previous = UserDefaults.standard.string(forKey: TimetableVault.activeKey).flatMap(UUID.init(uuidString:))
        UserDefaults.standard.set(next.id.uuidString, forKey: TimetableVault.activeKey)
        session = updated
        apply(saved, keepSelection: false)
        if interactive {
            CampusIdentity.rememberLogin(in: website)
            loginID = nil
        }
        if let previous, previous != next.id { try? TimetableVault.remove(previous) }
        try await loadSelected()
    }

    func selectCurrentWeek() {
        guard let index = cache?.index else { return }
        let calendar = SchoolTimetableProtocol.calendar
        let today = calendar.startOfDay(for: Date())
        let current = index.terms.first { $0.id == index.current }
        let candidates = [current].compactMap { $0 } + index.terms.filter { $0.id != index.current }
        for term in candidates {
            guard let days = calendar.dateComponents([.day], from: term.start, to: today).day,
                  days >= 0, days < term.weeks * 7 else { continue }
            select(term, week: days / 7 + 1)
            return
        }
        if let current { select(current, week: index.initialWeek(for: current)) }
    }

    func select(_ term: SchoolTerm, week: Int) {
        guard cache?.index.terms.contains(term) == true, (1...term.weeks).contains(week) else { return }
        job?.cancel()
        generation = UUID()
        busy = false
        selectedTerm = term
        selectedWeek = week
        message = nil
        if displayed == nil { run { try await self.loadSelected() } }
    }

    func refresh() {
        guard let session else { return }
        run {
            let (data, updated) = try await self.transport.fetch(session)
            let index = try SchoolTimetableProtocol.parseIndex(data)
            try Task.checkCancellation()
            guard self.session?.id == updated.id else { return }
            var saved = self.cache ?? SchoolTimetableCache(sessionID: session.id, index: index)
            saved.updateIndex(index)
            try self.commit(updated, saved)
            self.apply(saved, keepSelection: true)
            try await self.loadSelected()
        }
    }

    private func loadSelected() async throws {
        guard let session, let term = selectedTerm else { return }
        let number = selectedWeek
        let (data, updated) = try await transport.fetch(session, term: term, week: number)
        let fetched = try SchoolTimetableProtocol.parseWeek(data, term: term, number: number)
        try Task.checkCancellation()
        guard self.session?.id == updated.id, var saved = cache, saved.put(fetched, from: updated.id) else { return }
        try commit(updated, saved)
        cache = saved
    }

    private func commit(_ updated: TimetableSession, _ saved: SchoolTimetableCache) throws {
        do {
            try TimetableVault.save(updated)
            session = updated
            try TimetableVault.save(saved)
        } catch { throw TimetableFailure.storage }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        job?.cancel()
        let token = UUID()
        generation = token
        busy = true
        message = nil
        job = Task {
            defer { if generation == token { busy = false } }
            do { try await action() }
            catch {
                guard generation == token, !Task.isCancelled else { return }
                if case TimetableFailure.authentication = error, self.session != nil, self.loginID == nil { logout(allowSchoolReconnect: true) }
                if let failure = error as? TimetableFailure { message = failure.localizedDescription }
                else { message = "未能连接学校课表，请检查校园网络后重试。" }
            }
        }
    }
}
