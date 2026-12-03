import SwiftUI
import WebKit
import Security
import CryptoKit

private enum RechargeVault {
    typealias Pending = SchoolCardProtocol.PendingRecharge

    private static func query(_ owner: String) -> [String: Any] {
        let key = Data(SHA256.hash(data: Data(owner.utf8))).base64EncodedString()
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "UPCPocket.card.checkout.v1", kSecAttrAccount as String: key]
    }

    static func read(_ owner: String) throws -> Pending? {
        var request = query(owner)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = try? JSONDecoder().decode(Pending.self, from: data),
              value.amount > 0 else { throw SchoolCardError.storage }
        return value
    }

    static func create(_ pending: Pending, owner: String) throws {
        var request = query(owner)
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecValueData as String] = try JSONEncoder().encode(pending)
        let status = SecItemAdd(request as CFDictionary, nil)
        if status == errSecDuplicateItem { throw SchoolCardError.pending }
        guard status == errSecSuccess, try read(owner) == pending else { throw SchoolCardError.storage }
    }

    static func saveOrder(_ value: Pending, owner: String) throws {
        guard let stored = try read(owner), stored.attempt == value.attempt, stored.order == nil else { throw SchoolCardError.pending }
        let update = [kSecValueData as String: try JSONEncoder().encode(value)]
        guard SecItemUpdate(query(owner) as CFDictionary, update as CFDictionary) == errSecSuccess,
              try read(owner) == value else { throw SchoolCardError.storage }
    }

    static func remove(_ value: Pending, owner: String) throws {
        guard try read(owner) == value else { throw SchoolCardError.pending }
        guard SecItemDelete(query(owner) as CFDictionary) == errSecSuccess else { throw SchoolCardError.storage }
    }
}

private final class CardRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        CampusServerTrust.complete(challenge, completionHandler)
    }
}

@MainActor
final class SchoolCardStore: ObservableObject {
    static let shared = SchoolCardStore()
    @Published private(set) var authenticated = false
    @Published private(set) var balance: SchoolCardBalance?
    @Published private(set) var rows: [SchoolCardTransaction] = []
    @Published private(set) var totals: SchoolCardTotals?
    @Published private(set) var total: Int?
    @Published private(set) var hasMore = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var rechargeRules: SchoolCardProtocol.RechargeRules?
    @Published private(set) var orderMessage: String?
    @Published private(set) var pending: SchoolCardProtocol.PendingRecharge?
    private struct SavedSession: Codable {
        let token: String
        let owner: String
        let expires: Date
    }
    private let sessionKey = "card"
    private var sessionRestoreTried = false
    private var attemptedSchoolLogin: UUID?
    var websiteData: WKWebsiteDataStore { CampusIdentity.website }
    private var token: String?
    private var owner: String?
    private var month: Date?
    private var pageNumber = 0
    private var generation = UUID()
    private var job: Task<Void, Never>?
    private var jobSection: SchoolCardSection?
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        session = URLSession(configuration: config, delegate: CardRedirectBlocker(), delegateQueue: nil)
    }

    private func read(_ endpoint: SchoolCardProtocol.Endpoint, token: String) async throws -> Data {
        let url = endpoint.url
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("h5", forHTTPHeaderField: "synAccessSource")
        request.setValue("bearer " + token, forHTTPHeaderField: "synjones-auth")
        request.setValue("https://mb-xyk.upc.edu.cn/campus-card/", forHTTPHeaderField: "Referer")
        return try await response(to: request)
    }

    private func response(to request: URLRequest, signingIn: Bool = false) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw SchoolCardError.connection }
        if [401, 403].contains(http.statusCode) || (300..<400).contains(http.statusCode) || (signingIn && http.statusCode == 400) {
            throw signingIn ? SchoolCardError.authorization : SchoolCardError.login
        }
        guard http.statusCode == 200 else { throw SchoolCardError.connection }
        guard http.expectedContentLength <= Int64(SchoolCardProtocol.byteLimit) else { throw SchoolCardError.format }
        var data = Data()
        for try await byte in bytes {
            guard data.count < SchoolCardProtocol.byteLimit else { throw SchoolCardError.format }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    private func resolve(_ result: SchoolCardProtocol.LoginResult) async throws -> String {
        switch result {
        case .token(let token): return token
        case .rejected: throw SchoolCardError.authorization
        case .ticket(let ticket):
            // The school's H5 SSO client exchanges a one-time service ticket for a card token.
            // Both form fields carry that ticket. The app never reads the school password.
            var request = URLRequest(url: SchoolCardProtocol.tokenEndpoint, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("Basic bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm06bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm1fc2VjcmV0",
                             forHTTPHeaderField: "Authorization")
            request.setValue("https://mb-xyk.upc.edu.cn", forHTTPHeaderField: "Origin")
            request.setValue("https://mb-xyk.upc.edu.cn/plat/", forHTTPHeaderField: "Referer")
            request.setValue("h5", forHTTPHeaderField: "synAccessSource")
            request.httpBody = Data(CampusSpaceHTTP.query([
                ("username", ticket), ("password", ticket), ("grant_type", "password"), ("scope", "all"),
                ("loginFrom", "h5"), ("logintype", "sso"), ("device_token", "h5"), ("synAccessSource", "h5")
            ]).utf8)
            return try SchoolCardProtocol.exchangedToken(await response(to: request, signingIn: true))
        }
    }

    func restore(section: SchoolCardSection, month: Date?, allowsSchoolLogin: Bool = true) {
        guard !authenticated, !busy else { return }
        let login = CampusIdentity.shared.login
        let canReuse = allowsSchoolLogin && login != nil && attemptedSchoolLogin != login
        let saved = sessionRestoreTried ? nil : CampusSessionVault.read(SavedSession.self, key: sessionKey)
        sessionRestoreTried = true
        guard saved != nil || canReuse else { return }
        let website = self.websiteData
        run(in: section) {
            if let saved, saved.expires > Date(), let token = SchoolCardProtocol.token(saved.token) {
                do {
                    try await self.accept(token, expectedOwner: saved.owner, expiry: saved.expires, section: section, month: month)
                    return
                } catch SchoolCardError.login {
                    try Task.checkCancellation()
                    self.clearSession()
                }
            }
            guard canReuse, CampusIdentity.shared.login == login else { throw SchoolCardError.login }
            self.attemptedSchoolLogin = login
            let result: SchoolCardProtocol.LoginResult
            do {
                result = try await CampusSilentSignIn.read(entry: SchoolCardProtocol.entry, host: SchoolCardProtocol.host,
                                                          website: website) { view, url in
                    await SchoolCardWebSession.loginResult(in: view, url: url, website: website)
                }
            } catch CampusOnlineFailure.login {
                throw SchoolCardError.login
            } catch {
                if Task.isCancelled, self.attemptedSchoolLogin == login { self.attemptedSchoolLogin = nil }
                throw error
            }
            let token = try await self.resolve(result)
            try await self.accept(token, expectedOwner: saved?.owner, expiry: Date().addingTimeInterval(7 * 86400),
                                  section: section, month: month, save: true)
            self.attemptedSchoolLogin = nil
        }
    }

    func login(_ result: SchoolCardProtocol.LoginResult, section: SchoolCardSection, month: Date?) {
        logout(renewBrowser: false)
        run(in: section) {
            let token = try await self.resolve(result)
            try await self.accept(token, expectedOwner: nil, expiry: Date().addingTimeInterval(7 * 86400),
                                  section: section, month: month, save: true)
        }
    }

    private func accept(_ checked: String, expectedOwner: String?, expiry: Date, section: SchoolCardSection, month: Date?,
                        save: Bool = false) async throws {
        let data = try await read(.identity, token: checked)
        let id = try SchoolCardProtocol.owner(data)
        try Task.checkCancellation()
        if let expectedOwner, id != expectedOwner { throw SchoolCardError.login }
        if save { try CampusSessionVault.save(SavedSession(token: checked, owner: id, expires: expiry), key: sessionKey) }
        token = checked
        owner = id
        authenticated = true
        if section == .history {
            self.month = month
            try await loadPage(token: checked)
            try await loadSummary(token: checked)
        } else if section == .recharge {
            try await loadRecharge(token: checked, owner: id)
        } else { try await loadBalance(token: checked, owner: id) }
    }

    func clearVerifiedSession() {
        logout()
        Task { await CampusIdentity.clearCardWebsiteData() }
    }

    func refreshBalance() {
        guard let token, let owner else { return }
        run(in: .balance) { try await self.loadBalance(token: token, owner: owner) }
    }

    private func loadBalance(token: String, owner: String) async throws {
        let data = try await read(.balance, token: token)
        let value = try SchoolCardProtocol.balance(data, owner: owner)
        try Task.checkCancellation()
        balance = value
        PocketWidgetBridge.publishBalance(totalCents: value.total)
    }

    func history(month: Date?) {
        resetHistory()
        self.month = month
        guard let token else { return }
        run(in: .history) {
            try await self.loadPage(token: token)
            try await self.loadSummary(token: token)
        }
    }

    func more(all: Bool = false) {
        guard let token, !busy, hasMore else { return }
        run(in: .history) {
            var count = 0
            repeat {
                try await self.loadPage(token: token)
                count += 1
            } while all && self.hasMore && count < 20
        }
    }

    private func loadPage(token: String) async throws {
        let next = pageNumber + 1
        let data = try await read(.history(next, month), token: token)
        let page = try SchoolCardProtocol.page(data)
        try Task.checkCancellation()
        try SchoolCardProtocol.validate(page, number: next, previous: rows, previousTotal: total)
        rows.append(contentsOf: page.rows)
        total = page.total
        pageNumber = next
        hasMore = next < page.pages
    }

    private func loadSummary(token: String) async throws {
        let data = try await read(.summary(month), token: token)
        let summary = try SchoolCardProtocol.totals(data)
        try Task.checkCancellation()
        totals = summary
    }

    private func loadRules(token: String, owner: String) async throws -> SchoolCardProtocol.RechargeRules {
        let identity = try await read(.identity, token: token)
        guard try SchoolCardProtocol.owner(identity) == owner else { throw SchoolCardError.account }
        let front = try await read(.front, token: token)
        let config = try SchoolCardProtocol.rechargeConfig(front)
        let cards = try await read(.balance, token: token)
        try SchoolCardProtocol.checkRechargeCard(cards, owner: owner)
        let fee = try await read(.fee(config.feeID), token: token)
        let rules = try SchoolCardProtocol.rules(fee, config: config)
        try Task.checkCancellation()
        return rules
    }

    func prepareRecharge() {
        guard let token, let owner else { return }
        rechargeRules = nil
        run(in: .recharge) { try await self.loadRecharge(token: token, owner: owner) }
    }

    private func loadRecharge(token: String, owner: String) async throws {
        pending = try RechargeVault.read(owner)
        if let pending {
            if let order = pending.order {
                try await loadStatus(order: order, token: token, owner: owner)
            } else {
                orderMessage = "未取得校方订单号。请在校方订单和微信账单核对本次充值。"
            }
        } else {
            rechargeRules = try await loadRules(token: token, owner: owner)
        }
    }

    func checkout(amount: String, ready: @escaping @MainActor (Int64) -> Void) {
        guard let token, let owner, pending == nil, !busy, rechargeRules?.amount(amount) != nil else { return }
        run(in: .recharge) {
            let rules = try await self.loadRules(token: token, owner: owner)
            self.rechargeRules = rules
            guard let valid = rules.amount(amount) else { throw SchoolCardError.amount }
            let pending = SchoolCardProtocol.PendingRecharge(attempt: UUID(), amount: valid, started: Date(), order: nil)
            try RechargeVault.create(pending, owner: owner)
            self.pending = pending
            self.orderMessage = "返回后可核对本次充值。"
            ready(valid)
        }
    }

    func recordOrder(_ url: URL, checkout: UUID?) -> Bool {
        guard authenticated, let owner, var value = pending, checkout == value.attempt,
              let order = SchoolCardProtocol.orderID(url) else { return false }
        if let existing = value.order { return existing == order }
        do {
            value.order = order
            try RechargeVault.saveOrder(value, owner: owner)
            pending = value
            orderMessage = "已获取校方订单，可查询本笔付款结果。"
            return true
        } catch {
            message = SchoolCardError.storage.localizedDescription
            return false
        }
    }

    func checkOrder() {
        guard let token, let owner, let order = pending?.order, !busy else { return }
        run(in: .recharge) { try await self.loadStatus(order: order, token: token, owner: owner) }
    }

    private func loadStatus(order: String, token: String, owner: String) async throws {
        let data = try await read(.order(order), token: token)
        let result = try SchoolCardProtocol.orderStatus(data, order: order)
        try Task.checkCancellation()
        guard pending?.order == order else { return }
        orderMessage = result.message
        if result == .succeeded {
            try await loadBalance(token: token, owner: owner)
        }
    }

    func clearAfterChecking() {
        guard let owner, let pending, !busy else { return }
        do {
            try RechargeVault.remove(pending, owner: owner)
            self.pending = nil
            orderMessage = nil
            prepareRecharge()
        } catch {
            message = SchoolCardError.storage.localizedDescription
        }
    }

    func leave(_ section: SchoolCardSection) {
        if jobSection == section { cancel() }
        if section == .history { resetHistory() }
    }

    private func resetHistory() {
        rows = []
        totals = nil
        total = nil
        hasMore = false
        pageNumber = 0
        month = nil
    }

    private func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        jobSection = nil
        busy = false
    }

    func logout(renewBrowser: Bool = true) {
        cancel()
        clearSession()
        sessionRestoreTried = renewBrowser
        if renewBrowser { attemptedSchoolLogin = CampusIdentity.shared.login }
    }

    private func clearSession() {
        resetHistory()
        message = nil
        token = nil
        owner = nil
        balance = nil
        authenticated = false
        CampusSessionVault.remove(sessionKey)
        rechargeRules = nil
        pending = nil
        orderMessage = nil
        PocketWidgetBridge.publishBalance(totalCents: nil)
    }

    private func run(in section: SchoolCardSection, _ action: @escaping @MainActor () async throws -> Void) {
        cancel()
        let id = generation
        jobSection = section
        busy = true
        message = nil
        job = Task {
            defer {
                if generation == id {
                    busy = false
                    job = nil
                    jobSection = nil
                }
            }
            do { try Task.checkCancellation(); try await action() }
            catch {
                guard generation == id, !Task.isCancelled else { return }
                if case SchoolCardError.login = error { logout(renewBrowser: false) }
                else if !authenticated { sessionRestoreTried = false }
                message = ((error as? SchoolCardError) ?? .connection).localizedDescription
            }
        }
    }
}
