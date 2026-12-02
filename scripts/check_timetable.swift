import Foundation

@main
struct TimetableRegression {
    typealias Object = [String: Any]
    static func json(_ body: Object) throws -> Data { try JSONSerialization.data(withJSONObject: ["e": 0, "d": body]) }
    static func rejects(_ action: () throws -> Void) {
        do { try action() } catch { return }
        fatalError("Expected rejected input")
    }

    static func main() throws {
        let termInfo: Object = ["year": "2026-2027", "term": 1, "startday": "2026-9-06", "countweek": "19"]
        let params: Object = ["year": "2026-2027", "term": "1", "week": "2.0"]
        let index = try SchoolTimetableProtocol.parseIndex(json(["termInfo": [[:], termInfo, termInfo], "params": params]))
        let term = index.terms[0]
        precondition(index.terms.count == 1 && index.initialWeek(for: term) == 2)
        precondition(SchoolTimetableProtocol.date("2026-02-30") == nil)
        precondition(SchoolTimetableProtocol.date("2026-09-13")?.timeIntervalSince1970 == 1789228800)
        rejects { _ = try SchoolTimetableProtocol.parseIndex(json(["termInfo": [termInfo], "params": ["year": "wrong", "term": "1"]])) }
        do {
            _ = try SchoolTimetableProtocol.parseIndex(Data(#"{"e":10013}"#.utf8))
            fatalError("Expired session was accepted")
        } catch TimetableFailure.authentication {}

        let dates = (13...19).map { "2026-09-\($0)" }
        let entry: Object = ["course_name": "合成用例", "lessArr": [1, "1.0", 3, 4], "week": "1~3周，7"]
        func raw(row: Object?, dates: [String]) throws -> Data {
            var days = [Object](repeating: [:], count: 7)
            if let row { days[0] = ["c_1": [row]] }
            return try json(["classes": days, "weekdays": dates])
        }
        func parse(_ row: Object?) throws -> SchoolClassWeek {
            try SchoolTimetableProtocol.parseWeek(raw(row: row, dates: dates), term: term, number: 2)
        }
        let valid = entry
        let week = try parse(valid)
        precondition(week.meetings.map(\.first) == [1, 3] && week.meetings.map(\.last) == [1, 4])
        precondition(week.meetings.last?.time == "09:55–11:30")
        precondition(SchoolTimetableProtocol.clock("12：20~13：15", first: 13, last: 14) == "12:20–13:15")
        precondition(SchoolTimetableProtocol.clock(nil, first: 13, last: 14) == nil)
        let empty = try parse(nil)
        precondition(empty.meetings.isEmpty && empty.dates.count == 7)
        for change in [["week": "3,4"], ["lessArr": [15]], ["lessArr": [true]], ["lessArr": [3.5]], ["course_name": ""]] as [Object] {
            rejects { _ = try parse(valid.merging(change) { _, new in new }) }
        }
        rejects { _ = try SchoolTimetableProtocol.parseWeek(raw(row: valid, dates: Array(dates.dropFirst()) + ["2026-09-20"]), term: term, number: 2) }
        let alice = UUID(), bob = UUID()
        var cache = SchoolTimetableCache(sessionID: alice, index: index)
        precondition(cache.put(week, from: alice))
        let bytes = try JSONEncoder().encode(cache)
        let restored = try SchoolTimetableCache.restore(bytes, for: alice)
        precondition(restored.week(for: term, number: 2)?.meetings.count == 2)
        rejects { _ = try SchoolTimetableCache.restore(bytes, for: bob) }
        var newLogin = SchoolTimetableCache(sessionID: bob, index: index)
        precondition(!newLogin.put(week, from: alice) && newLogin.weeks.isEmpty)
        precondition(cache.put(empty, from: alice) && cache.weeks.count == 1)
        precondition(!SchoolTimetableEndpoint.isSchedulePage(SchoolTimetableEndpoint.login))
        precondition(SchoolTimetableEndpoint.isSchedulePage(SchoolTimetableEndpoint.page))
        precondition(!SchoolTimetableEndpoint.isSchedulePage(URL(string: "https://cas.upc.edu.cn/auth/continue")!))
        precondition(!SchoolTimetableEndpoint.isSchedulePage(URL(string: "https://app.upc.edu.cn/other")!))
        for url in ["https://cas.upc.edu.cn.invalid/cas/login", "https://cas.upc.edu.cn:4430/cas/login",
                    "https://name@cas.upc.edu.cn/cas/login", "http://app.upc.edu.cn/site/weekschedule/index",
                    "https://app.upc.edu.cn/site/weekschedule/%2e%2e/index"] {
            precondition(!SchoolTimetableEndpoint.isSchedulePage(URL(string: url)!))
        }
        print("Timetable protocol, offline cache, session isolation and navigation checks passed")
    }
}
