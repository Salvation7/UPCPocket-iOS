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
        print("Card fixtures passed (identity, balances, totals, pagination, month range and login scope)")
    }
}
