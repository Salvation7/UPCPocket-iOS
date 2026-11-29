import Foundation

@main
struct CheckCampusSpaces {
    typealias Object = [String: Any]

    static func main() throws {
        try classrooms()
        try library()
        try reservationRecords()
        try seatReadResponses()
        print("Offline classroom and library protocol checks passed.")
    }

    private static func reservationRecords() throws {
        let row: Object = ["id": 3, "onDate":"2026-11-25", "begin":"09:00", "end":"10:00", "loc":"测试馆 01", "stat":"预约"]
        let current = try LibraryReservationRecord.parse(["status":"success","data":[row]], history: false)
        precondition(current.count == 1 && current[0].location == "测试馆 01" && current[0].begin == "09:00")
        let none = try LibraryReservationRecord.parse(["status":"success","data":NSNull()], history: false)
        precondition(none.isEmpty)
        let past = try LibraryReservationRecord.parse(["code":0,"data":["reservations":[row]]], history:true)
        precondition(past.first?.id == "3")
        rejects { try LibraryReservationRecord.parse(["data":["count":0]], history: true) }
        rejects { try LibraryReservationRecord.parse(["data":[row,row]], history: false) }
        rejects { try LibraryReservationRecord.parse(["data":[["id":3]]], history: false) }
        rejects { try LibraryReservationRecord.parse(["status":"success"], history: false) }
        do {
            _ = try LibraryReservationRecord.parse(["code":"12","data":NSNull()], history: false)
            preconditionFailure("Expired seat session was reported as empty.")
        } catch CampusSpaceError.loginRequired {}
    }

    private static func seatReadResponses() throws {
        do {
            _ = try CampusSeatProtocol.chaoxingData(["success": false, "msg": "您当前未登录"])
            preconditionFailure("Expired Chaoxing session was accepted.")
        } catch CampusSpaceError.loginRequired {}
        _ = try CampusSeatProtocol.chaoxingData(["success": true, "data": [Object]()])

        do {
            _ = try CampusSeatProtocol.tangdaowanSeats(["code": "20", "status": "fail"], status: 200, items: [Object]())
            preconditionFailure("Rejected Tangdaowan query was reported as empty.")
        } catch CampusSpaceError.libraryRequestRejected {}
        do {
            _ = try CampusSeatProtocol.tangdaowanSeats(["code": 12], status: 200, items: nil)
            preconditionFailure("Expired Tangdaowan session was accepted.")
        } catch CampusSpaceError.loginRequired {}
        rejects { try CampusSeatProtocol.tangdaowanSeats(["status": "success"], status: 200, items: nil) }
        let noSeats = try CampusSeatProtocol.tangdaowanSeats(["status": "success"], status: 200, items: [Object]())
        precondition(noSeats.isEmpty)
    }

    private static func rejects<T>(_ block: () throws -> T) {
        do {
            _ = try block()
            preconditionFailure("Invalid school response was accepted")
        } catch CampusSpaceError.invalidResponse {
            // This is the required fail-closed response for malformed input.
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
    }

    private static func classrooms() throws {
        for campus in ["唐岛湾校区", "古镇口校区"] {
            let building = "测试楼"
            let a: Object = ["code":"a", "name":"101", "xqm":campus, "jxlm":building, "num":"32"]
            let b: Object = ["code":"b", "name":"102", "xqm":campus, "jxlm":building, "num":0]
            var data: Object = ["all":[building:[a,b]], "js":[building:[b]], "listLh":[["id":building]]]
            func parse() throws -> ClassroomSearchResult {
                try ClassroomSearchResult.parse(["e":0, "d":data], campus: campus, building: "全部")
            }
            let partial = try parse()
            precondition(partial.rooms.filter(\.free).map(\.id) == ["b"])
            precondition(partial.rooms.map(\.capacity) == [32, nil])
            precondition(partial.buildings == ["全部", building])
            data["js"] = [Any]()
            let empty = try parse()
            precondition(empty.rooms.count == 2 && empty.rooms.allSatisfy { !$0.free })
            data["js"] = [building:[["code":"unknown"]]]
            rejects { try parse() }
            data.removeValue(forKey: "js")
            rejects { try parse() }
            data["js"] = [Any]()
            data["all"] = [building:[a,a]]
            rejects { try parse() }
        }
    }

    private static func library() throws {
        let day = Date(timeIntervalSince1970: 0)   // Thursday in Qingdao
        let hours = ["thurStartTime":"08:00", "thurEndTime":"21:30"]
        var row: Object = ["id":7, "firstLevelName":"测试馆", "secondLevelName":"二层", "capacity":"60",
                           "curUsedCount":12, "isOpen":0, "seatEngineSpecialTime":hours]
        let rooms = try CampusSeatProtocol.rooms(["seatRoomList":[row]], date: day)
        precondition(rooms.count == 1)
        let room = rooms[0]
        precondition(room.name == "测试馆 · 二层" && room.capacity == 60 && room.occupied == 12)
        let map: [Object] = [["seatNum":"A02", "xleft":"20.5", "ytop":4, "width":12, "height":6, "rotate":90],
                             ["seatNum":"A01", "xleft":0, "ytop":4, "width":12, "height":6]]
        let config: Object = ["timeUnit":15, "minReserveDuration":0.5, "reserveDuration":2]
        var detail: Object = ["seatConfig":config, "seatRoom":row, "seatAttributes":[["seatNum":"A02", "isReserve":0]]]
        func layout(_ positions: [Object]) throws -> RoomLayout {
            try CampusSeatProtocol.layout(detail: detail, map: positions, room: room, date: day)
        }
        let valid = try layout(map)
        precondition(valid.open && valid.disabled == ["A02"] && valid.seats.map(\.id) == ["A01", "A02"])
        precondition(valid.seats[1].frame.minX == 20.5 && valid.seats[1].rotation == 90)
        precondition(valid.hours == SeatInterval(start: 480, end: 1290))
        precondition(valid.step == 15 && valid.minimum == 30 && valid.maximum == 120)
        rejects { try layout([map[0], map[0]]) }
        let occupied = try CampusSeatProtocol.occupied(["seatReserves":[["seatNum":"A01"]]])
        precondition(occupied == ["A01"])
        rejects { try CampusSeatProtocol.occupied(["seatReserves":[["id":"A01"]]]) }
        rejects { try CampusSeatProtocol.occupied(Object()) }
        detail.removeValue(forKey: "seatAttributes")
        let unknownRules = try layout(map)
        precondition(!unknownRules.open)
        row["id"] = 8
        detail["seatRoom"] = row
        rejects { try layout(map) }
    }
}
