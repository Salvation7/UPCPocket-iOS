import Foundation
import CoreGraphics

enum CampusSpaceError: LocalizedError {
    case invalidResponse, loginRequired, unavailable, rateLimited, libraryRequestRejected

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "学校返回的数据格式有变化，暂时无法显示。"
        case .loginRequired: return "请先完成学校登录，再重新查询。"
        case .unavailable: return "学校服务暂时无法访问，请检查网络后重试。"
        case .rateLimited: return "学校服务提示请求过于频繁，请稍后再查。"
        case .libraryRequestRejected: return "馆方拒绝了本次查询，请在馆方页面查看提示后重试。"
        }
    }
}

enum CampusSpaceDate {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
    static func day(_ date: Date) -> String {
        let d = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }
    static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

enum CampusSpaceFields {
    static func field(_ obj: [String: Any], _ key: String) -> String? {
        let value: String?
        if let text = obj[key] as? String { value = text }
        else if let number = obj[key] as? NSNumber { value = number.stringValue }
        else { value = nil }
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct ClassroomItem: Identifiable {
    let id: String
    let name: String
    let building: String
    let capacity: Int?
    let free: Bool
}

struct ClassroomSearchResult {
    let buildings: [String]
    let rooms: [ClassroomItem]

    static func parse(_ root: [String: Any], campus: String, building: String) throws -> Self {
        typealias Object = [String: Any]
        func groups(_ raw: Any?) throws -> [String: [Object]] {
            if let obj = raw as? [String: [Object]] { return obj }
            if let arr = raw as? [Any], arr.isEmpty { return [:] }
            throw CampusSpaceError.invalidResponse
        }
        guard CampusSpaceFields.field(root, "e") == "0", let data = root["d"] as? Object,
              let choices = data["listLh"] as? [Object] else { throw CampusSpaceError.invalidResponse }
        let all = try groups(data["all"])
        let free = try groups(data["js"])
        let buildings = try choices.map { row -> String in
            guard let id = CampusSpaceFields.field(row, "id") else { throw CampusSpaceError.invalidResponse }
            return id
        }
        var rooms: [ClassroomItem] = []
        var seen = Set<String>()
        guard Set(free.keys).isSubset(of: Set(all.keys)) else { throw CampusSpaceError.invalidResponse }
        for (group, entries) in all {
            let codes = try Set((free[group] ?? []).map { item -> String in
                guard let code = CampusSpaceFields.field(item, "code") else { throw CampusSpaceError.invalidResponse }
                return code
            })
            var groupIDs = Set<String>()
            for item in entries {
                guard let code = CampusSpaceFields.field(item, "code"), let name = CampusSpaceFields.field(item, "name"),
                      item["xqm"] as? String == campus, item["jxlm"] as? String == group,
                      building == "全部" || building == group, seen.insert(code).inserted else {
                    throw CampusSpaceError.invalidResponse
                }
                groupIDs.insert(code)
                let capacity = CampusSpaceFields.field(item, "num").flatMap(Int.init)
                rooms.append(ClassroomItem(id: code, name: name, building: group,
                                           capacity: capacity.flatMap { $0 > 0 ? $0 : nil }, free: codes.contains(code)))
            }
            guard codes.isSubset(of: groupIDs) else { throw CampusSpaceError.invalidResponse }
        }
        return Self(buildings: ["全部"] + Set(buildings).subtracting(["全部"]).sorted(),
                    rooms: rooms.sorted { ($0.building, $0.name) < ($1.building, $1.name) })
    }
}

struct SeatRoom: Identifiable {
    let id: String
    let name: String
    let capacity: Int?
    let occupied: Int?
}

struct LibraryReservationRecord: Identifiable {
    let id: String
    let day: String
    let begin: String
    let end: String
    let location: String
    let status: String?

    static func parse(_ root: [String: Any], history: Bool) throws -> [Self] {
        try CampusSeatProtocol.validateTangdaowanResponse(root)
        guard let data = root["data"] else { throw CampusSpaceError.invalidResponse }
        if !history, data is NSNull { return [] }
        let value: Any? = history ? (data as? [String: Any])?["reservations"] : data
        guard let rows = value as? [[String: Any]], rows.count <= 500 else { throw CampusSpaceError.invalidResponse }
        var seen = Set<String>()
        return try rows.map { row in
            func field(_ key: String) -> String? {
                guard let value = CampusSpaceFields.field(row, key)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty, value.count <= 500 else { return nil }
                return value
            }
            guard let id = field("id"), seen.insert(id).inserted, let day = field("date") ?? field("onDate"),
                  let begin = field("begin"), let end = field("end"), let location = field("location") ?? field("loc") else {
                throw CampusSpaceError.invalidResponse
            }
            return Self(id: id, day: day, begin: begin, end: end, location: location, status: field("stat") ?? field("status"))
        }
    }
}

struct SeatPosition: Identifiable {
    let id: String
    let frame: CGRect
    let rotation: Double
}

struct SeatInterval: Equatable {
    let start: Int
    let end: Int
    var label: String { "\(CampusSpaceDate.clock(start))–\(CampusSpaceDate.clock(end))" }
}

struct RoomLayout {
    let seats: [SeatPosition]
    let disabled: Set<String>
    let open: Bool
    let hours: SeatInterval
    let step: Int
    let minimum: Int
    let maximum: Int
}

enum CampusSeatProtocol {
    typealias Object = [String: Any]

    static func chaoxingData(_ root: Object) throws -> Any {
        if root["success"] as? Bool == false, let message = root["msg"] as? String,
           message.contains("未登录") { throw CampusSpaceError.loginRequired }
        guard root["success"] as? Bool == true, let data = root["data"] else {
            throw CampusSpaceError.unavailable
        }
        return data
    }

    static func validateTangdaowanResponse(_ root: Object) throws {
        if let code = CampusSpaceFields.field(root, "code") {
            if code == "12" { throw CampusSpaceError.loginRequired }
            guard ["0", "200"].contains(code) else { throw CampusSpaceError.libraryRequestRejected }
        }
        if let status = CampusSpaceFields.field(root, "status")?.lowercased(),
           !["1", "true", "success"].contains(status) { throw CampusSpaceError.libraryRequestRejected }
        if let success = CampusSpaceFields.field(root, "success")?.lowercased(),
           !["1", "true"].contains(success) { throw CampusSpaceError.libraryRequestRejected }
    }

    static func tangdaowanSeats(_ root: Object, status: Int, items: Any?) throws -> [Object] {
        if [401, 403].contains(status) { throw CampusSpaceError.loginRequired }
        if status == 429 { throw CampusSpaceError.rateLimited }
        guard status == 200 else { throw CampusSpaceError.unavailable }
        try validateTangdaowanResponse(root)
        guard let rows = items as? [Object], rows.count <= 4000 else { throw CampusSpaceError.invalidResponse }
        return rows
    }

    static func integer(_ row: Object, _ key: String) -> Int? { CampusSpaceFields.field(row, key).flatMap(Int.init) }
    static func decimal(_ row: Object, _ key: String) -> Double? {
        guard let n = CampusSpaceFields.field(row, key).flatMap(Double.init), n.isFinite else { return nil }
        return n
    }
    private static func minutes(_ string: String?) -> Int? {
        let parts = string?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }
    private static func hours(_ row: Object?, date: Date) -> SeatInterval? {
        guard let row else { return nil }
        let key = ["sun","mon","tues","wed","thur","fri","sat"][CampusSpaceDate.calendar.component(.weekday, from: date) - 1]
        guard let start = minutes(row[key + "StartTime"] as? String), let end = minutes(row[key + "EndTime"] as? String),
              end > start else { return nil }
        return SeatInterval(start: start, end: end)
    }

    static func rooms(_ value: Any, date: Date) throws -> [SeatRoom] {
        guard let data = value as? Object, let rows = data["seatRoomList"] as? [Object] else {
            throw CampusSpaceError.invalidResponse
        }
        var seen = Set<String>()
        return try rows.compactMap { row in
            guard let id = CampusSpaceFields.field(row, "id"), Int(id) != nil, seen.insert(id).inserted else {
                throw CampusSpaceError.invalidResponse
            }
            let opens = hours(row["seatSpecialTime"] as? Object, date: date) ?? hours(row["seatEngineSpecialTime"] as? Object, date: date)
            guard opens != nil else { return nil }
            let name = ["firstLevelName","secondLevelName","thirdLevelName"].compactMap { CampusSpaceFields.field(row, $0) }.joined(separator: " · ")
            return SeatRoom(id: id, name: name.isEmpty ? "区域 \(id)" : name, capacity: integer(row, "capacity"), occupied: integer(row, "curUsedCount"))
        }
    }

    static func layout(detail: Any, map: Any, room: SeatRoom, date: Date) throws -> RoomLayout {
        guard let data = detail as? Object, let config = data["seatConfig"] as? Object, let info = data["seatRoom"] as? Object,
              CampusSpaceFields.field(info, "id") == room.id,
              let step = integer(config, "timeUnit"), (1...1440).contains(step),
              let openHours = hours(info["seatSpecialTime"] as? Object, date: date)
                ?? hours(info["seatEngineSpecialTime"] as? Object, date: date)
                ?? hours(config["commonTimeConfig"] as? Object, date: date) else { throw CampusSpaceError.invalidResponse }
        let attributes = data["seatAttributes"] as? [Object]
        var disabled = Set<String>()
        for attr in attributes ?? [] {
            guard let id = CampusSpaceFields.field(attr, "seatNum"), let rule = integer(attr, "isReserve"), [0,1].contains(rule) else {
                throw CampusSpaceError.invalidResponse
            }
            if rule == 0 { disabled.insert(id) }
        }
        guard let positions = map as? [Object] else { throw CampusSpaceError.invalidResponse }
        var ids = Set<String>()
        let seats = try positions.map { row -> SeatPosition in
            guard let id = CampusSpaceFields.field(row, "seatNum"), ids.insert(id).inserted,
                  let x = decimal(row, "xleft"), let y = decimal(row, "ytop"),
                  let w = decimal(row, "width"), let h = decimal(row, "height"),
                  abs(x) <= 1_000_000, abs(y) <= 1_000_000,
                  w > 0, h > 0, w <= 100_000, h <= 100_000 else { throw CampusSpaceError.invalidResponse }
            return SeatPosition(id: id, frame: CGRect(x: x, y: y, width: w, height: h), rotation: decimal(row, "rotate") ?? 0)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        func duration(_ key: String, fallback: Int) -> Int {
            guard let n = decimal(config, key), n > 0, n <= 24 else { return fallback }
            return Int(n * 60)
        }
        return RoomLayout(seats: seats, disabled: disabled, open: attributes != nil && integer(info, "isOpen") == 0,
                          hours: openHours, step: step, minimum: duration("minReserveDuration", fallback: step),
                          maximum: duration("reserveDuration", fallback: 1440))
    }

    static func occupied(_ value: Any) throws -> Set<String> {
        guard let obj = value as? Object, let occupied = obj["seatReserves"] as? [Object] else { throw CampusSpaceError.invalidResponse }
        return try Set(occupied.map {
            guard let id = CampusSpaceFields.field($0, "seatNum") else { throw CampusSpaceError.invalidResponse }
            return id
        })
    }
}
