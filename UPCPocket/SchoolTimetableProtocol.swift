import Foundation
import CoreFoundation

enum TimetableFailure: LocalizedError {
    case authentication, schema, service, storage

    var errorDescription: String? {
        switch self {
        case .authentication: return "课表会话已失效，请重新登录。"
        case .schema: return "学校响应中的课表格式或日期异常，请稍后刷新。"
        case .service: return "学校课表服务暂时无法响应，请稍后再试。"
        case .storage: return "无法读写本机课表，请解锁设备后重试。"
        }
    }
}

enum SchoolTimetableEndpoint {
    static let page = URL(string: "https://app.upc.edu.cn/site/weekschedule/index")!
    static let index = URL(string: "https://app.upc.edu.cn/timetable/wap/default/get-index")!
    static let week = URL(string: "https://app.upc.edu.cn/timetable/wap/default/get-datatmp")!
    static let login = URL(string: "https://cas.upc.edu.cn/cas/login?service=https://app.upc.edu.cn/a_upc/api/cas/login?redirect=https%3A%2F%2Fapp.upc.edu.cn%2Fsite%2Fweekschedule%2Findex&from=wap&noAutoRedirect=1")!

    static func allowsDocument(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              parts.path == parts.percentEncodedPath, !parts.path.contains(".."),
              !parts.path.contains("\\") else { return false }
        switch parts.host?.lowercased() {
        case "cas.upc.edu.cn": return parts.path.hasPrefix("/cas/")
        case "app.upc.edu.cn":
            return parts.path == "/a_upc/api/cas/login" || parts.path.hasPrefix("/site/weekschedule/")
                || parts.path.hasPrefix("/timetable/wap/default/")
        default: return false
        }
    }
}

struct SchoolTerm: Identifiable, Codable, Hashable {
    struct ID: Codable, Hashable { let year: String; let term: String }
    let id: ID
    let start: Date
    let weeks: Int
    var label: String {
        let season = ["1": "秋季", "2": "春季", "3": "夏季"][id.term] ?? "第\(id.term)学期"
        return "\(id.year) \(season)"
    }
}

struct SchoolTermIndex: Codable {
    let terms: [SchoolTerm]
    let current: SchoolTerm.ID?
    let currentWeek: Int?

    func initialWeek(for term: SchoolTerm) -> Int {
        guard current == term.id, let currentWeek, (1...term.weeks).contains(currentWeek) else { return 1 }
        return currentWeek
    }
}

struct SchoolClassMeeting: Identifiable, Codable {
    let id: UUID
    let name: String
    let day: Date
    let first: Int
    let last: Int
    let weekLabel: String
    let teacher: String?
    let room: String?
    let time: String?
    let courseType: String?
    let credit: String?
    var periodLabel: String { first == last ? "第\(first)节" : "第\(first)–\(last)节" }
}

struct SchoolClassWeek: Codable {
    let term: SchoolTerm
    let number: Int
    let dates: [Date]
    let meetings: [SchoolClassMeeting]
    let fetchedAt: Date
}

enum SchoolTimetableProtocol {
    typealias Object = [String: Any]
    static let maxBytes = 2 * 1024 * 1024
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private static func text(_ value: Any?) -> String? {
        var result: String?
        if let value = value as? String { result = value }
        else if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { result = value.stringValue }
        let clean = result?.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean?.isEmpty == false ? clean : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let string = text(value), let number = Double(string) else { return nil }
        return Int(exactly: number)
    }

    static func date(_ input: String) -> Date? {
        guard input.range(of: #"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$"#, options: .regularExpression) != nil else { return nil }
        let numbers = input.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        let components = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    private static func envelope(_ raw: Data) throws -> Object {
        guard raw.count <= maxBytes else { throw TimetableFailure.schema }
        guard let root = (try? JSONSerialization.jsonObject(with: raw)) as? Object, let code = integer(root["e"]) else {
            let prefix = String(decoding: raw.prefix(4096), as: UTF8.self).lowercased()
            if prefix.contains("<"), prefix.contains("统一身份认证") || prefix.contains("/cas/login") || prefix.contains("type=\"password\"") {
                throw TimetableFailure.authentication
            }
            throw TimetableFailure.schema
        }
        if code == 10013 { throw TimetableFailure.authentication }
        guard code == 0 else { throw TimetableFailure.service }
        guard let body = root["d"] as? Object else { throw TimetableFailure.schema }
        return body
    }

    static func parseIndex(_ raw: Data) throws -> SchoolTermIndex {
        let body = try envelope(raw)
        guard let entries = body["termInfo"] as? [Any] else { throw TimetableFailure.schema }
        var terms: [SchoolTerm] = []
        for case let entry as Object in entries {
            guard let year = text(entry["year"]), let semester = text(entry["term"]),
                  let start = text(entry["startday"]).flatMap(date),
                  let weeks = integer(entry["countweek"]), (1...30).contains(weeks) else { continue }
            let id = SchoolTerm.ID(year: year, term: semester)
            if !terms.contains(where: { $0.id == id }) { terms.append(SchoolTerm(id: id, start: start, weeks: weeks)) }
        }
        guard !terms.isEmpty else { throw TimetableFailure.schema }
        let params = body["params"] as? Object
        var current: SchoolTerm.ID?
        if let year = text(params?["year"]), let semester = text(params?["term"]) {
            current = SchoolTerm.ID(year: year, term: semester)
            guard terms.contains(where: { $0.id == current }) else { throw TimetableFailure.schema }
        }
        return SchoolTermIndex(terms: terms, current: current, currentWeek: integer(params?["week"]))
    }

    private static func label(_ source: String, includes week: Int) -> Bool {
        let delimiters = CharacterSet(charactersIn: ",，、;；").union(.whitespacesAndNewlines)
        let tokens = source.components(separatedBy: delimiters).filter { !$0.isEmpty }
        var found = false
        for var token in tokens {
            if token.hasSuffix("周") { token.removeLast() }
            guard token.range(of: #"^[0-9]{1,2}([-~—－][0-9]{1,2})?$"#, options: .regularExpression) != nil else { return false }
            let pair = token.components(separatedBy: CharacterSet(charactersIn: "-~—－")).compactMap { Int($0) }
            guard let a = pair.first, let b = pair.last, a <= b else { return false }
            if (a...b).contains(week) { found = true }
        }
        return found
    }

    // School notice of 2020-05-25 gives times for periods 1–12 only.
    // https://news.upc.edu.cn/info/1446/98819.htm
    private static let officialStarts = ["08:00","08:50","09:55","10:45","11:35","14:00","14:50","15:55","16:45","19:00","19:50","20:40"]
    private static let officialEnds = ["08:45","09:35","10:40","11:30","12:20","14:45","15:35","16:40","17:30","19:45","20:35","21:25"]
    private static let timeExpression = try! NSRegularExpression(pattern: #"([0-9]{1,2})\s*[:：]\s*([0-9]{2})\s*[~～–—-]\s*([0-9]{1,2})\s*[:：]\s*([0-9]{2})"#)

    static func clock(_ source: String?, first: Int, last: Int) -> String? {
        if let source {
            let string = source as NSString
            if let match = timeExpression.firstMatch(in: source, range: NSRange(location: 0, length: string.length)) {
                let values = (1...4).compactMap { Int(string.substring(with: match.range(at: $0))) }
                let (h, m, endH, endM) = (values[0], values[1], values[2], values[3])
                if h < 24, m < 60, endM < 60, endH < 24 || (endH == 24 && endM == 0), h * 60 + m < endH * 60 + endM {
                    return String(format: "%02d:%02d–%02d:%02d", h, m, endH, endM)
                }
            }
        }
        guard (1...officialStarts.count).contains(first), (first...14).contains(last), last <= officialEnds.count else { return nil }
        return "\(officialStarts[first - 1])–\(officialEnds[last - 1])"
    }

    static func parseWeek(_ raw: Data, term: SchoolTerm, number: Int, now: Date = Date()) throws -> SchoolClassWeek {
        let body = try envelope(raw)
        guard (1...term.weeks).contains(number), let classes = body["classes"] as? [Object], classes.count == 7,
              let strings = body["weekdays"] as? [String], strings.count == 7 else { throw TimetableFailure.schema }
        let dates = strings.compactMap(date)
        guard dates.count == 7 else { throw TimetableFailure.schema }
        var meetings: [SchoolClassMeeting] = []
        for (i, cells) in classes.enumerated() {
            let expected = calendar.date(byAdding: .day, value: 7 * (number - 1) + i, to: term.start)
            guard dates[i] == expected else { throw TimetableFailure.schema }
            for (key, contents) in cells where key.hasPrefix("c_") {
                guard key.range(of: #"^c_[0-9]{1,2}$"#, options: .regularExpression) != nil,
                      let cell = Int(key.dropFirst(2)) else { throw TimetableFailure.schema }
                if contents is NSNull { continue }
                guard let rows = contents as? [Object], rows.isEmpty || (1...14).contains(cell) else { throw TimetableFailure.schema }
                for row in rows {
                    guard let name = text(row["course_name"]), let weekLabel = text(row["week"]), label(weekLabel, includes: number),
                          let periods = row["lessArr"] as? [Any], !periods.isEmpty else { throw TimetableFailure.schema }
                    let integers = periods.compactMap(integer)
                    guard integers.count == periods.count, integers.allSatisfy({ (1...14).contains($0) }) else { throw TimetableFailure.schema }
                    var groups: [ClosedRange<Int>] = []
                    for period in Set(integers).sorted() {
                        if let last = groups.last, last.upperBound + 1 == period {
                            groups[groups.count - 1] = last.lowerBound...period
                        } else { groups.append(period...period) }
                    }
                    for group in groups {
                        let first = group.lowerBound, last = group.upperBound
                        meetings.append(SchoolClassMeeting(id: UUID(), name: name, day: dates[i], first: first, last: last,
                            weekLabel: weekLabel, teacher: text(row["teacher"]), room: text(row["location"]),
                            time: clock(text(row["course_time"]), first: first, last: last),
                            courseType: text(row["course_type"]), credit: text(row["credit"])))
                    }
                }
            }
        }
        meetings.sort { ($0.day, $0.first, $0.last, $0.name) < ($1.day, $1.first, $1.last, $1.name) }
        return SchoolClassWeek(term: term, number: number, dates: dates, meetings: meetings, fetchedAt: now)
    }
}

struct SchoolTimetableCache: Codable {
    let sessionID: UUID
    var index: SchoolTermIndex
    var weeks: [SchoolClassWeek] = []

    static func restore(_ data: Data, for sessionID: UUID) throws -> Self {
        let cache = try JSONDecoder().decode(Self.self, from: data)
        guard cache.sessionID == sessionID else { throw TimetableFailure.storage }
        return cache
    }

    func week(for term: SchoolTerm, number: Int) -> SchoolClassWeek? {
        weeks.first { $0.term == term && $0.number == number }
    }

    mutating func updateIndex(_ newIndex: SchoolTermIndex) {
        index = newIndex
        weeks.removeAll { !newIndex.terms.contains($0.term) }
    }

    mutating func put(_ week: SchoolClassWeek, from sessionID: UUID) -> Bool {
        guard self.sessionID == sessionID, index.terms.contains(week.term) else { return false }
        weeks.removeAll { $0.term.id == week.term.id && $0.number == week.number }
        weeks.append(week)
        return true
    }
}
