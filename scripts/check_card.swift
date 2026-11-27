import Foundation

@main
enum CardFixture {
    static func object(_ value: String) -> Data { Data(("{\"code\":200,\"data\":" + value + "}").utf8) }

    static func rejects(_ action: () throws -> Void) {
        do {
            try action()
            fatalError("Expected the synthetic card response to be rejected")
        } catch {}
    }

    static func checkRecharge() throws {
        let front: [String: Any] = [
            "code": 200,
            "data": ["getFrontConfig": #"{"recharge":"123","rechargeMaxAmount":"70.99"}"#,
                     "getEcardConfig": #"{"type":2}"#]
        ]
        let config = try SchoolCardProtocol.rechargeConfig(JSONSerialization.data(withJSONObject: front))
        precondition(config.feeID == "123" && config.initialMaximum == 7000)
        func rules(_ minimum: Any, _ maximum: Any, mode: String = "0", presets: String = "10,20,30") throws -> SchoolCardProtocol.RechargeRules {
            let item: [String: Any] = ["flag": "0000000" + mode, "retain_money": minimum, "maxmoney": maximum, "layout": presets]
            return try SchoolCardProtocol.rules(JSONSerialization.data(withJSONObject: ["feeitem": item]), config: config)
        }
        let defaults = try rules(NSNull(), NSNull())
        let zeroNumber = try rules("", 0)
        let zeroString = try rules(0, "0")
        precondition(defaults.minimum == 1 && defaults.maximum == 7000 && zeroNumber.maximum == 7000 && zeroString.maximum == 999900)
        let preset = try rules("10.0000", "50.500", mode: "1", presets: "5,10,10.0,20.50,100")
        precondition(preset.minimum == 1000 && preset.presets == [1000, 2050] && preset.amount("20.50") == 2050 && preset.amount("20") == nil)
        let integers = try rules(1, 60, mode: "2", presets: "1.50,20,30")
        precondition(integers.amount("20") == 2000 && integers.amount("20.00") == 2000 && integers.amount("20.01") == nil)
        for text in ["", "0", "01", "1.", ".1", "1.001", "1e1", "-1", "+1", "71", "１２"] { precondition(defaults.amount(text) == nil) }
        let custom = try rules(10, 200, presets: "20,50,100,200")
        precondition(SchoolCardProtocol.displayedRechargeAmounts(custom) == [2000, 3000, 5000, 10000, 20000])
        precondition(!SchoolCardProtocol.displayedRechargeAmounts(preset).contains(3000))
        let schoolLogin = URL(string: "https://cas.upc.edu.cn/cas/login")!
        let loginCallback = URL(string: "http://mb-xyk.upc.edu.cn/berserker-auth/cas/login/wislearn?ticket=synthetic")!
        let signInHosts: Set<String> = ["cas.upc.edu.cn", "i.upc.edu.cn", "portal.upc.edu.cn"]
        let schoolRedirects = [
            SchoolCardProtocol.entry, schoolLogin, SchoolCardProtocol.rechargePage,
            URL(string: "https://mb-xyk.upc.edu.cn/campus-card/cardRecharge")!,
            URL(string: "https://mb-xyk.upc.edu.cn/berserker-base/redirect?fixture=1")!,
        ]
        precondition(schoolRedirects.allSatisfy {
            SchoolCardProtocol.allowsDocument($0, signInHosts: signInHosts, allowsCashier: false)
        })
        precondition(SchoolCardProtocol.secureLoginCallback(loginCallback)?.scheme == "https")
        precondition(SchoolCardProtocol.secureLoginCallback(URL(string: "http://not-school.test/berserker-auth/cas/login/wislearn")!) == nil)
        for link in ["http://mb-xyk.upc.edu.cn/berserker-base/redirect",
                     "https://mb-xyk.upc.edu.cn.invalid/berserker-base/redirect",
                     "https://mb-xyk.upc.edu.cn:444/berserker-base/redirect",
                     "https://name@mb-xyk.upc.edu.cn/berserker-base/redirect"] {
            precondition(!SchoolCardProtocol.allowsDocument(URL(string: link)!, signInHosts: signInHosts, allowsCashier: true))
        }
        let cashierContinuation = URL(string: "https://wx.tenpay.com/cgi-bin/example")!
        precondition(!SchoolCardProtocol.allowsDocument(cashierContinuation, signInHosts: signInHosts, allowsCashier: false))
        precondition(SchoolCardProtocol.allowsDocument(cashierContinuation, signInHosts: signInHosts, allowsCashier: true))
        precondition(SchoolCardProtocol.cashierOrder(cashierContinuation) == nil)
        let withSecrets = URL(string: "https://fixture:private@mb-xyk.upc.edu.cn/campus-card/2026112500000001?ticket=private#secret")!
        precondition(SchoolCardProtocol.navigationRoute(withSecrets) == "https://mb-xyk.upc.edu.cn/campus-card/…")
        let external = URL(string: "https://cashier.invalid/anything?token=private")!
        precondition(SchoolCardProtocol.navigationRoute(external) == "https://cashier.invalid")
        precondition(SchoolCardProtocol.navigationRoute(URL(string: "weixin://wap/pay?token=private")!) == nil)
        for value: Any in [true, -1, "10.005", ["a"], "3e1"] { rejects { _ = try rules(value, 100) } }
        rejects { _ = try rules(100, 10) }
        rejects { _ = try rules(1, 20, mode: "1", presets: "30,40") }

        let owner = "S12345678"
        let own = try SchoolCardProtocol.owner(object(#"{"user":{"sno":"S12345678","username":"S12345678"}}"#))
        precondition(own == owner)
        let cards = object(#"{"card":[{"sno":"10000002","account":"11"},{"sno":"S12345678","account":"10","lostflag":false,"freezeflag":"0"}]}"#)
        try SchoolCardProtocol.checkRechargeCard(cards, owner: owner)
        rejects { try SchoolCardProtocol.checkRechargeCard(cards, owner: "10000001") }
        rejects { try SchoolCardProtocol.checkRechargeCard(object(#"{"card":[{"sno":"S12345678","account":"10","lostflag":"0","freezeflag":true}]}"#), owner: owner) }

        let id = "2026112500000001"
        let base = "https://mb-xyk.upc.edu.cn"
        let callback = URL(string: base + "/payment/?name=result&orderid=" + id)!
        precondition(SchoolCardProtocol.orderID(callback) == id)
        let upgrade = SchoolCardProtocol.securePaymentCallback(URL(string: "http://mb-xyk.upc.edu.cn/payment/?name=result&orderid=" + id)!)
        precondition(upgrade == callback)
        for link in [base + "/payment/?orderid=123", callback.absoluteString + "&orderid=" + id,
                     base + "/plat/?orderid=" + id, "http://example.invalid/payment/?orderid=" + id] {
            precondition(SchoolCardProtocol.securePaymentCallback(URL(string: link)!) == nil)
        }
        var cashier = URLComponents(string: "https://wx.tenpay.com/cgi-bin/mmpayweb-bin/checkmweb")!
        cashier.queryItems = ["prepay_id", "sign", "package"].map { URLQueryItem(name: $0, value: "fixture") } +
            [URLQueryItem(name: "redirect_url", value: callback.absoluteString)]
        precondition(SchoolCardProtocol.cashierOrder(cashier.url!) == callback)
        cashier.queryItems?.append(URLQueryItem(name: "redirect_url", value: callback.absoluteString))
        precondition(SchoolCardProtocol.cashierOrder(cashier.url!) == nil)
        precondition(SchoolCardProtocol.wechatPayment(URL(string: "weixin://wap/pay?fixture=yes")!))
        for link in ["weixin://wap/other?a=b", "weixin://wap/pay", "weixin://other/pay?a=b", "weixin://wap/pay?a=b#f"] {
            precondition(!SchoolCardProtocol.wechatPayment(URL(string: link)!))
        }
        let statuses: [(String, SchoolCardProtocol.OrderStatus)] = [("1", .succeeded), ("0", .failed), ("2", .expired), ("99", .unknown)]
        func result(_ order: String, _ status: String) -> Data {
            Data(#"{"code":200,"orderList":[{"orderid":"\#(order)","status":"\#(status)"}]}"#.utf8)
        }
        for (status, expected) in statuses {
            let value = try SchoolCardProtocol.orderStatus(result(id, status), order: id)
            precondition(value == expected)
        }
        rejects { _ = try SchoolCardProtocol.orderStatus(result("2026112500000002", "1"), order: id) }
        rejects { _ = try SchoolCardProtocol.orderStatus(Data(#"{"code":403,"orderList":[]}"#.utf8), order: id) }
        let pending = SchoolCardProtocol.PendingRecharge(attempt: UUID(), amount: 2000, started: Date(), order: id)
        let restored = try JSONDecoder().decode(SchoolCardProtocol.PendingRecharge.self, from: JSONEncoder().encode(pending))
        precondition(pending == restored)
    }

    static func main() throws {
        let id = try SchoolCardProtocol.owner(object(#"{"user":{"sno":"10000001","username":"10000001"}}"#))
        precondition(id == "10000001")
        rejects { _ = try SchoolCardProtocol.owner(object(#"{"sno":"10000001","user":{"username":"10000002"}}"#)) }
        rejects { _ = try SchoolCardProtocol.owner(object("{}")) }
        let money = try SchoolCardProtocol.balance(object(#"{"card":[{"sno":"10000002"},{"sno":"10000001","db_balance":"1230.00","unsettle_amount":15}]}"#), owner: id)
        precondition(SchoolCardProtocol.money(money.total) == "¥12.45" && money.pending == 15 && money.settled == 1230)
        let invalid = [
            #"{"card":[{"sno":"10000002","db_balance":100,"unsettle_amount":0}]}"#,
            #"{"card":[{"sno":"10000001","db_balance":100}]}"#,
            #"{"card":[{"sno":"10000001","db_balance":"123.45","unsettle_amount":0}]}"#,
            #"{"card":[{"sno":"10000001","db_balance":true,"unsettle_amount":0}]}"#,
            #"{"card":[{"sno":"10000001","db_balance":"9223372036854775807","unsettle_amount":1}]}"#,
            #"{"card":[{"sno":"10000001"},{"sno":"10000001"}]}"#
        ]
        for value in invalid { rejects { _ = try SchoolCardProtocol.balance(object(value), owner: id) } }
        let first = try SchoolCardProtocol.page(object(#"{"total":2,"pages":2,"records":[{"orderId":"a","tranamt":"815.0","typeFrom":"2","jndatetimeStr":"10:00"}]}"#))
        let second = try SchoolCardProtocol.page(object(#"{"total":2,"pages":2,"records":[{"orderId":"b","tranamt":1100,"typeFrom":1,"effectdateStr":"09:00","resume":"充值"}]}"#))
        try SchoolCardProtocol.validate(first, number: 1, previous: [], previousTotal: nil)
        try SchoolCardProtocol.validate(second, number: 2, previous: first.rows, previousTotal: 2)
        precondition(SchoolCardProtocol.money(first.rows[0].amount) == "−¥8.15" && second.rows[0].amount == 1100)
        rejects { try SchoolCardProtocol.validate(first, number: 2, previous: first.rows, previousTotal: 2) }
        rejects { try SchoolCardProtocol.validate(second, number: 2, previous: first.rows, previousTotal: 3) }
        rejects { _ = try SchoolCardProtocol.page(object(#"{"total":1,"pages":1,"records":[{"orderId":"a","tranamt":1,"typeFrom":0,"effectdateStr":"10:00"}]}"#)) }
        let empty = try SchoolCardProtocol.page(object(#"{"total":0,"pages":0,"records":[]}"#))
        try SchoolCardProtocol.validate(empty, number: 1, previous: [], previousTotal: nil)
        let totals = try SchoolCardProtocol.totals(object(#"{"income":1100,"expenses":"815.00"}"#))
        precondition(totals.income == 1100 && totals.expenses == 815)
        do {
            _ = try SchoolCardProtocol.owner(Data(#"{"code":401,"data":{}}"#.utf8))
            fatalError("Expected expired login")
        } catch SchoolCardError.login {}
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2024, month: 2, day: 15))!
        let url = SchoolCardProtocol.Endpoint.history(2, date).url
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.contains(URLQueryItem(name: "current", value: "2")))
        precondition(items.contains(URLQueryItem(name: "timeTo", value: "2024-02-29")))
        precondition(!items.contains(where: { $0.name == "sno" }))
        let origin = "https://mb-xyk.upc.edu.cn"
        precondition(SchoolCardProtocol.resultToken(URL(string: origin + "/plat/?synjones-auth=bearer%20synthetic")!) == "synthetic")
        for link in [
            origin + "/plat/?ticket=synthetic",
            origin + "/plat/?synjones-auth=x&ticket=y",
            origin + "/plat/?synjones-auth=x&synjones-auth=y",
            origin + "/other/?synjones-auth=x",
            origin + "/plat/%2e%2e/other?synjones-auth=x",
            "https://example.invalid/plat/?synjones-auth=x",
            "http://mb-xyk.upc.edu.cn/plat/?synjones-auth=x"
        ] { precondition(SchoolCardProtocol.resultToken(URL(string: link)!) == nil) }
        try checkRecharge()
        print("Card fixtures passed (identity, balances, turnover, recharge rules, account checks, checkout URLs and order recovery)")
    }
}
