import CoreFoundation
import Foundation

struct SchoolCardBalance {
    let settled: Int64
    let pending: Int64
    let total: Int64
}

struct SchoolCardTransaction: Identifiable {
    let id: String
    let title: String
    let time: String
    let amount: Int64
}

struct SchoolCardPage {
    let rows: [SchoolCardTransaction]
    let total: Int
    let pages: Int
}

struct SchoolCardTotals {
    let income: Int64
    let expenses: Int64
}

enum SchoolCardError: LocalizedError {
    case login, authorization, account, format, connection, pagination, blockedCard, amount, pending, storage

    var errorDescription: String? {
        switch self {
        case .login: return "校园卡登录已失效，请重新登录。"
        case .authorization: return "校方未能授权校园卡登录，请重新连接。若仍失败，请在校方校园卡页面核对权限。"
        case .account: return "无法确认本人的校园卡，请在校方页面核对。"
        case .format: return "校方数据格式暂无法识别，请在校方页面核对。"
        case .connection: return "未能连接校园卡服务，请检查校园网络后重试。"
        case .pagination: return "流水分页发生变化，请刷新后重试。"
        case .blockedCard: return "该校园卡已挂失或冻结，无法充值。"
        case .amount: return "充值金额不符合学校当前规则。"
        case .pending: return "本次充值仍待核对，请先查看校方订单和微信账单。"
        case .storage: return "无法读取或保存本次充值记录，请解锁设备后重试。"
        }
    }
}

enum SchoolCardProtocol {
    static let host = "mb-xyk.upc.edu.cn"
    static let cashierHost = "wx.tenpay.com"
    static let entry = URL(string: "https://mb-xyk.upc.edu.cn/berserker-auth/cas/redirect/wislearn?targetUrl=https%3A%2F%2Fmb-xyk.upc.edu.cn%2Fplat%2F%3Fname%3DloginTransit")!
    static let tokenEndpoint = URL(string: "https://mb-xyk.upc.edu.cn/berserker-auth/oauth/token")!
    static let rechargePage = URL(string: "https://mb-xyk.upc.edu.cn/campus-card/?name=cardRecharge")!
    static let guide = URL(string: "https://nic.upc.edu.cn/7489/list.htm")!
    static let pageSize = 50
    static let byteLimit = 2 * 1024 * 1024

    enum Endpoint {
        case identity, balance, history(Int, Date?), summary(Date?), front, fee(String), order(String)

        var url: URL {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = SchoolCardProtocol.host
            var query = [URLQueryItem(name: "synAccessSource", value: "h5")]
            switch self {
            case .identity: parts.path = "/berserker-base/user"
            case .front: parts.path = "/berserker-app/frontInfo"
            case .fee(let id):
                parts.path = "/charge/feeitem/singleFeeitem"
                query = [URLQueryItem(name: "feeitemid", value: id)]
            case .order(let id):
                parts.path = "/charge/order/personal_data"
                query.append(URLQueryItem(name: "orderid", value: id))
            case .balance:
                parts.path = "/berserker-app/ykt/tsm/queryCard"
                query = [URLQueryItem(name: "scene", value: "recharge")]
            case .history(let page, let month):
                parts.path = "/berserker-search/search/personal/turnover"
                query += Self.range(page, month)
            case .summary(let month):
                parts.path = "/berserker-search/statistics/turnover/count"
                query += Self.range(1, month)
            }
            parts.queryItems = query
            return parts.url!
        }

        private static func range(_ page: Int, _ month: Date?) -> [URLQueryItem] {
            var query = [URLQueryItem(name: "size", value: String(pageSize)), URLQueryItem(name: "current", value: String(page))]
            if let month {
                // Use the same calendar as the month picker, including near midnight.
                let calendar = Calendar(identifier: .gregorian)
                if let days = calendar.range(of: .day, in: .month, for: month) {
                    let prefix = String(format: "%04d-%02d-", calendar.component(.year, from: month), calendar.component(.month, from: month))
                    query.append(URLQueryItem(name: "timeFrom", value: prefix + "01"))
                    query.append(URLQueryItem(name: "timeTo", value: prefix + String(days.count)))
                }
            }
            return query
        }
    }

    static func money(_ fen: Int64) -> String {
        let cents = fen.magnitude % 100
        return (fen < 0 ? "−¥" : "¥") + String(fen.magnitude / 100) + "." + (cents < 10 ? "0" : "") + String(cents)
    }

    private static func text(_ value: Any?) -> String? {
        if let s = value as? String { return s.isEmpty ? nil : s }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        return nil
    }

    private static func integer(_ value: Any?) throws -> Int64 {
        guard let s = text(value) else { throw SchoolCardError.format }
        let split = s.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let whole = split.first, !whole.isEmpty,
              split.count == 1 || (!split[1].isEmpty && split[1].allSatisfy({ $0 == "0" })),
              let amount = Int64(whole) else { throw SchoolCardError.format }
        return amount
    }

    private static func dataObject(_ data: Data) throws -> [String: Any] {
        guard data.count <= byteLimit,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw SchoolCardError.format }
        let code = try integer(root["code"])
        if code == 401 || code == 403 { throw SchoolCardError.login }
        if code == 1, ["msg", "message", "m"].contains(where: { text(root[$0])?.contains("未授权") == true }) {
            throw SchoolCardError.authorization
        }
        guard code == 200, let object = root["data"] as? [String: Any] else { throw SchoolCardError.format }
        return object
    }

    static func owner(_ data: Data) throws -> String {
        var ids = Set<String>()
        func visit(_ object: [String: Any], depth: Int) throws {
            for (key, value) in object {
                if ["sno", "username", "userName", "studentId", "studentNo"].contains(key) {
                    guard let id = text(value), id.range(of: #"\A(?:[0-9]{8,16}|[SZM][0-9]{8}|TS[0-9]{9}|BY[0-9]{10})\z"#,
                                                         options: .regularExpression) != nil else { throw SchoolCardError.account }
                    ids.insert(id)
                } else if depth < 3, let nested = value as? [String: Any] { try visit(nested, depth: depth + 1) }
            }
        }
        try visit(dataObject(data), depth: 0)
        guard ids.count == 1, let id = ids.first else { throw SchoolCardError.account }
        return id
    }

    static func balance(_ data: Data, owner: String) throws -> SchoolCardBalance {
        guard let cards = try dataObject(data)["card"] as? [[String: Any]] else { throw SchoolCardError.format }
        let own = cards.filter { text($0["sno"]) == owner }
        guard own.count == 1, let card = own.first else { throw SchoolCardError.account }
        let settled = try integer(card["db_balance"])
        let pending = try integer(card["unsettle_amount"])
        let (total, overflow) = settled.addingReportingOverflow(pending)
        guard !overflow else { throw SchoolCardError.format }
        return SchoolCardBalance(settled: settled, pending: pending, total: total)
    }

    static func totals(_ data: Data) throws -> SchoolCardTotals {
        let object = try dataObject(data)
        let income = try integer(object["income"])
        let expenses = try integer(object["expenses"])
        guard income >= 0, expenses >= 0 else { throw SchoolCardError.format }
        return SchoolCardTotals(income: income, expenses: expenses)
    }

    static func page(_ data: Data) throws -> SchoolCardPage {
        let object = try dataObject(data)
        guard let records = object["records"] as? [[String: Any]], records.count <= pageSize,
              let total = Int(exactly: try integer(object["total"])), total >= records.count,
              let pages = Int(exactly: try integer(object["pages"])), pages >= 0,
              pages > 0 || total == 0 else { throw SchoolCardError.pagination }
        let rows = try records.map { row -> SchoolCardTransaction in
            let amount = try integer(row["tranamt"])
            let direction = text(row["typeFrom"])
            guard amount >= 0, direction == "1" || direction == "2",
                  let id = text(row["orderId"]), let time = text(row["jndatetimeStr"]) ?? text(row["effectdateStr"])
            else { throw SchoolCardError.format }
            return SchoolCardTransaction(id: id, title: text(row["resume"]) ?? "校园卡交易",
                                         time: time, amount: direction == "2" ? -amount : amount)
        }
        guard Set(rows.map(\.id)).count == rows.count else { throw SchoolCardError.pagination }
        return SchoolCardPage(rows: rows, total: total, pages: pages)
    }

    static func validate(_ page: SchoolCardPage, number: Int, previous: [SchoolCardTransaction], previousTotal: Int?) throws {
        let seen = Set(previous.map(\.id))
        guard number >= 1, (number <= page.pages || (number == 1 && page.total == 0)),
              previousTotal == nil || previousTotal == page.total, !page.rows.contains(where: { seen.contains($0.id) }),
              !page.rows.isEmpty || page.total == 0 else { throw SchoolCardError.pagination }
        let loaded = previous.count + page.rows.count
        guard number < page.pages ? loaded < page.total : loaded == page.total else { throw SchoolCardError.pagination }
    }

    static func secureHost(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }

    static func isResult(_ url: URL) -> Bool {
        guard secureHost(url) == host, let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              !path.contains("%"), !path.contains("\\"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return false }
        return path == "/plat" || path.hasPrefix("/plat/") || path.hasPrefix("/campus-card/")
    }

    static func token(_ raw: String?) -> String? {
        guard var raw else { return nil }
        if raw.lowercased().hasPrefix("bearer ") { raw.removeFirst(7) }
        guard (1...16384).contains(raw.utf8.count), raw.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return raw
    }

    enum LoginResult: Equatable {
        case token(String), ticket(String), rejected
    }

    static func loginResult(_ url: URL) -> LoginResult? {
        guard isResult(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { return nil }
        let credentials = items.filter { $0.name == "synjones-auth" || $0.name == "ticket" }
        let visitors = items.filter { $0.name == "visitor" }
        if visitors.count > 1 || visitors.first?.value == "1" { return .rejected }
        guard !credentials.isEmpty else { return nil }
        guard credentials.count == 1, parts.fragment == nil else { return .rejected }
        let credential = credentials[0]
        if credential.name == "synjones-auth", let value = token(credential.value) { return .token(value) }
        let names = items.filter { $0.name == "name" }.map(\.value)
        if credential.name == "ticket", ["/plat", "/plat/"].contains(parts.percentEncodedPath),
           names == ["loginTransit"], let ticket = credential.value,
           (1...16384).contains(ticket.utf8.count), ticket.utf8.allSatisfy({ (33...126).contains($0) }) {
            return .ticket(ticket)
        }
        return .rejected
    }

    static func secureCASCallback(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == host, parts.port == nil || parts.port == 80,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath == "/berserker-auth/cas/login/wislearn" else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
    }

    static func exchangedToken(_ data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SchoolCardError.format
        }
        guard root["error"] == nil, let value = token(root["access_token"] as? String) else {
            throw SchoolCardError.authorization
        }
        return value
    }

    struct RechargeConfig {
        let feeID: String
        let initialMaximum: Int64?
    }

    struct RechargeRules {
        let feeID: String
        let minimum: Int64
        let maximum: Int64
        let presets: [Int64]
        let presetOnly: Bool
        let integerOnly: Bool

        func amount(_ input: String) -> Int64? {
            guard let cents = try? SchoolCardProtocol.yuan(input, configuration: false),
                  cents >= minimum, cents <= maximum,
                  !integerOnly || cents.isMultiple(of: 100), !presetOnly || presets.contains(cents) else { return nil }
            return cents
        }
    }

    private static func yuan(_ raw: String, configuration: Bool) throws -> Int64 {
        let pieces = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), let integral = pieces.first, (1...11).contains(integral.count),
              integral == "0" || integral.first != "0", integral.utf8.allSatisfy({ (48...57).contains($0) }),
              let whole = Int64(integral) else { throw SchoolCardError.amount }
        var cents: Int64 = 0
        if pieces.count == 2 {
            let fraction = pieces[1]
            guard (1...(configuration ? 32 : 2)).contains(fraction.count),
                  fraction.utf8.allSatisfy({ (48...57).contains($0) }),
                  fraction.dropFirst(2).allSatisfy({ $0 == "0" }),
                  let value = Int64(fraction.prefix(2)) else { throw SchoolCardError.amount }
            cents = fraction.count == 1 ? value * 10 : value
        }
        return whole * 100 + cents
    }

    private static func configured(_ value: Any?) throws -> Int64? {
        guard let value, !(value is NSNull) else { return nil }
        guard let raw = text(value) else {
            if (value as? String) == "" { return nil }
            throw SchoolCardError.format
        }
        return try yuan(raw, configuration: true)
    }

    static func rechargeConfig(_ data: Data) throws -> RechargeConfig {
        let front = try dataObject(data)
        func nested(_ key: String) throws -> [String: Any] {
            guard let raw = front[key] as? String,
                  let value = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { throw SchoolCardError.format }
            return value
        }
        let settings = try nested("getFrontConfig")
        guard try text(nested("getEcardConfig")["type"]) == "2", let fee = text(settings["recharge"]),
              (1...10).contains(fee.count), fee.utf8.allSatisfy({ (48...57).contains($0) }) else { throw SchoolCardError.format }
        let maximum = try configured(settings["rechargeMaxAmount"]).map { $0 / 100 * 100 }
        return RechargeConfig(feeID: fee, initialMaximum: maximum)
    }

    static func checkRechargeCard(_ data: Data, owner: String) throws {
        guard let cards = try dataObject(data)["card"] as? [[String: Any]] else { throw SchoolCardError.format }
        let own = cards.filter { text($0["sno"]) == owner }
        guard own.count == 1, let card = own.first, let account = text(card["account"]),
              (1...24).contains(account.count), account.utf8.allSatisfy({ (48...57).contains($0) }) else { throw SchoolCardError.account }
        for key in ["lostflag", "freezeflag"] {
            if let number = card[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                if number.boolValue { throw SchoolCardError.blockedCard }
            } else if text(card[key]) != "0" && text(card[key]) != "false" { throw SchoolCardError.blockedCard }
        }
    }

    static func rules(_ data: Data, config: RechargeConfig) throws -> RechargeRules {
        guard data.count <= byteLimit, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw SchoolCardError.format }
        if let code = root["code"] {
            let value = try integer(code)
            if value == 401 || value == 403 { throw SchoolCardError.login }
            guard value == 200 else { throw SchoolCardError.format }
        }
        guard let item = root["feeitem"] as? [String: Any], let flag = text(item["flag"]), flag.count >= 8 else { throw SchoolCardError.format }
        let mode = flag[flag.index(flag.startIndex, offsetBy: 7)]
        guard "012".contains(mode) else { throw SchoolCardError.format }
        let minimum = max(try configured(item["retain_money"]) ?? 0, 1)
        var limit = config.initialMaximum ?? 0
        if let feeMaximum = try configured(item["maxmoney"]), feeMaximum != 0 || item["maxmoney"] is String { limit = feeMaximum }
        let maximum = limit == 0 ? 999900 : limit
        guard minimum <= maximum else { throw SchoolCardError.format }
        var presets: [Int64] = []
        for raw in (text(item["layout"]) ?? "").split(separator: ",") {
            let value = try yuan(raw.trimmingCharacters(in: .whitespaces), configuration: false)
            guard value > 0 else { throw SchoolCardError.format }
            if value >= minimum, value <= maximum, mode != "2" || value.isMultiple(of: 100), !presets.contains(value) { presets.append(value) }
        }
        guard presets.count <= 30, mode != "1" || !presets.isEmpty else { throw SchoolCardError.format }
        return RechargeRules(feeID: config.feeID, minimum: minimum, maximum: maximum, presets: presets,
                             presetOnly: mode == "1", integerOnly: mode == "2")
    }

    static func orderID(_ url: URL) -> String? {
        guard secureHost(url) == host, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil,
              ["/payment/", "/payment", "/payment/index", "/payment/result"].contains(parts.percentEncodedPath) else { return nil }
        let values = (parts.queryItems ?? []).filter { $0.name == "orderid" }
        guard values.count == 1, let id = values[0].value, (8...40).contains(id.count),
              id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }

    static func securePaymentCallback(_ url: URL) -> URL? {
        if orderID(url) != nil { return url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host?.lowercased() == host, parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 80 else { return nil }
        parts.scheme = "https"
        parts.port = nil
        guard let upgraded = parts.url, orderID(upgraded) != nil else { return nil }
        return upgraded
    }

    static func tenpay(_ url: URL) -> Bool {
        secureHost(url) == cashierHost && url.fragment == nil &&
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == "/cgi-bin/mmpayweb-bin/checkmweb"
    }

    static func displayedRechargeAmounts(_ rules: RechargeRules) -> [Int64] {
        var amounts = rules.presets
        if rules.amount("30") == 3000, !amounts.contains(3000) { amounts.append(3000) }
        return amounts.sorted()
    }

    static func navigationRoute(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme, ["http", "https"].contains(scheme),
              let domain = parts.host?.lowercased(), domain.utf8.count <= 253,
              domain.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil else { return nil }

        let schoolHosts = [host, "cas.upc.edu.cn", "i.upc.edu.cn", "portal.upc.edu.cn", cashierHost]
        guard schoolHosts.contains(domain) else { return "\(scheme)://\(domain)" }
        let segments = parts.percentEncodedPath.split(separator: "/")
        let sanitized = segments.prefix(6).map { segment in
            let name = String(segment)
            return name.range(of: #"^[A-Za-z][A-Za-z._!\-]{0,23}$"#, options: .regularExpression) != nil ? name : "…"
        }.joined(separator: "/")
        let suffix = segments.count > 6 ? "/…" : ""
        return "\(scheme)://\(domain)/\(sanitized)\(suffix)"
    }

    static func cashierOrder(_ url: URL) -> URL? {
        guard tenpay(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        for key in ["prepay_id", "sign", "package", "redirect_url"] {
            let values = items.filter { $0.name == key }
            guard values.count == 1, let value = values.first?.value, (1...8192).contains(value.utf8.count) else { return nil }
        }
        guard let value = items.first(where: { $0.name == "redirect_url" })?.value,
              let url = URL(string: value) else { return nil }
        return securePaymentCallback(url)
    }

    static func wechatPayment(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return url.absoluteString.utf8.count <= 16384 && parts.scheme == "weixin" && parts.host == "wap" &&
            parts.percentEncodedPath == "/pay" && parts.user == nil && parts.password == nil && parts.port == nil &&
            parts.fragment == nil && parts.percentEncodedQuery?.isEmpty == false
    }

    struct PendingRecharge: Codable, Equatable {
        let attempt: UUID
        let amount: Int64
        let started: Date
        var order: String?
    }

    enum OrderStatus {
        case succeeded, failed, expired, unknown

        var message: String {
            switch self {
            case .succeeded: return "校方已确认本笔订单支付成功。"
            case .failed: return "校方记录本笔订单支付失败。"
            case .expired: return "校方记录本笔订单已超时。"
            case .unknown: return "校方尚未确认本笔订单的支付结果。"
            }
        }
    }

    static func orderStatus(_ data: Data, order: String) throws -> OrderStatus {
        guard data.count <= byteLimit, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw SchoolCardError.format }
        let code = try integer(root["code"])
        if code == 401 || code == 403 { throw SchoolCardError.login }
        guard code == 200, let list = root["orderList"] as? [[String: Any]], list.count == 1,
              let match = list.first, text(match["orderid"]) == order else { throw SchoolCardError.account }
        switch text(match["status"]) {
        case "1": return .succeeded
        case "0": return .failed
        case "2": return .expired
        default: return .unknown
        }
    }
}
