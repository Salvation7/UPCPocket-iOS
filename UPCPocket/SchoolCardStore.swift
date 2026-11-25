import SwiftUI
import WebKit

private final class CardRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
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
    @Published private(set) var hasOrder = false
    private(set) var websiteData = WKWebsiteDataStore.nonPersistent()
    private(set) var checkoutID: UUID?
    private var orderID: String?
    private var token: String?
    private var owner: String?
    private var month: Date?
    private var pageNumber = 0
    private var generation = UUID()
    private var job: Task<Void, Never>?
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
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw SchoolCardError.connection }
        if [401, 403].contains(http.statusCode) || (300..<400).contains(http.statusCode) { throw SchoolCardError.login }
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

    func login(_ candidate: String, section: SchoolCardSection, month: Date?) {
        logout(renewBrowser: false)
        guard let checked = SchoolCardProtocol.token(candidate) else { message = SchoolCardError.login.localizedDescription; return }
        run {
            let data = try await self.read(.identity, token: checked)
            let id = try SchoolCardProtocol.owner(data)
            try Task.checkCancellation()
            self.token = checked
            self.owner = id
            self.authenticated = true
            if section == .history {
                self.month = month
                try await self.loadPage(token: checked)
                try await self.loadSummary(token: checked)
            } else if section == .recharge {
                self.rechargeRules = try await self.loadRules(token: checked, owner: id)
            } else { try await self.loadBalance(token: checked, owner: id) }
        }
    }

    func refreshBalance() {
        guard let token, let owner else { return }
        run { try await self.loadBalance(token: token, owner: owner) }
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
        run {
            try await self.loadPage(token: token)
            try await self.loadSummary(token: token)
        }
    }

    func more(all: Bool = false) {
        guard let token, !busy, hasMore else { return }
        run {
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
        run { self.rechargeRules = try await self.loadRules(token: token, owner: owner) }
    }

    func checkout(amount: String, ready: @escaping @MainActor (Int64) -> Void) {
        guard let token, let owner, !busy, rechargeRules?.amount(amount) != nil else { return }
        run {
            let rules = try await self.loadRules(token: token, owner: owner)
            self.rechargeRules = rules
            guard let valid = rules.amount(amount) else { throw SchoolCardError.amount }
            self.checkoutID = UUID()
            self.orderID = nil
            self.hasOrder = false
            self.orderMessage = nil
            ready(valid)
        }
    }

    func recordOrder(_ url: URL, checkout: UUID?) {
        guard authenticated, let checkout, checkout == checkoutID, orderID == nil,
              let order = SchoolCardProtocol.orderID(url) else { return }
        orderID = order
        hasOrder = true
        orderMessage = "已获取校方订单，可查询本笔付款结果。"
    }

    func checkOrder() {
        guard let token, let orderID, !busy else { return }
        run {
            let data = try await self.read(.order(orderID), token: token)
            let result = try SchoolCardProtocol.orderStatus(data, order: orderID)
            try Task.checkCancellation()
            self.orderMessage = result
        }
    }

    func resetHistory() {
        cancel()
        rows = []
        totals = nil
        total = nil
        hasMore = false
        pageNumber = 0
        month = nil
        message = nil
    }

    func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }

    func logout(renewBrowser: Bool = true) {
        resetHistory()
        token = nil
        owner = nil
        balance = nil
        authenticated = false
        if renewBrowser { websiteData = .nonPersistent() }
        rechargeRules = nil
        orderID = nil
        checkoutID = nil
        hasOrder = false
        orderMessage = nil
        PocketWidgetBridge.publishBalance(totalCents: nil)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        cancel()
        let id = generation
        busy = true
        message = nil
        job = Task {
            defer { if generation == id { busy = false; job = nil } }
            do { try Task.checkCancellation(); try await action() }
            catch {
                guard generation == id, !Task.isCancelled else { return }
                if case SchoolCardError.login = error { logout() }
                message = ((error as? SchoolCardError) ?? .connection).localizedDescription
            }
        }
    }
}
