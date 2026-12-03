import Foundation

@main
struct GradesRegression {
    static func main() throws {
        let index = try SchoolGrades.index(json(#"{"e":0,"d":{"terms":[{"year":"2026-2027","term":1},{"year":"2025-2026","term":"2"}],"params":{"year":"2026-2027","xq":1}}}"#))
        precondition(index.terms.count == 2 && index.current == index.terms[0])
        precondition(index.current?.form.map(\.0) == ["year", "xq", "kcmc"])
        precondition(index.current?.form.map(\.1) == ["2026-2027", "1", ""])
        try expectInvalid { _ = try SchoolGrades.index(json(#"{"e":0,"d":{"terms":[{"year":"2026-2027","term":"1"},{"year":"2026-2027","term":1}]}}"#)) }
        try expectInvalid { _ = try SchoolGrades.index(json(#"{"e":0,"d":{"terms":[{"year":"2026-2027","term":1}],"params":{"year":"2026-2027","xq":2}}}"#)) }

        let courses = try SchoolGrades.courses(json(#"{"e":"0","d":{"list":[{"kcmc":"测试课程","kccj":92,"xf":"1.5","kclx":"必修"},{"kcmc":"测试课程","kccj":null,"kclx":null,"xf":"1.5 units"}]}}"#))
        precondition(courses.map(\.id) == [0, 1])
        precondition(courses[0].score == "92" && courses[0].credits == Decimal(string: "1.5"))
        precondition(courses[1].score == nil && courses[1].credits == nil)
        let empty = try SchoolGrades.courses(json(#"{"e":0,"d":{"list":[]}}"#))
        precondition(empty.isEmpty)
        try expectInvalid { _ = try SchoolGrades.courses(json(#"{"e":0,"d":{}}"#)) }
        try expectInvalid { _ = try SchoolGrades.courses(json(#"{"e":0,"d":{"list":[{"kcmc":"测试课程","kccj":false,"kclx":"必修"}]}}"#)) }
        do {
            _ = try SchoolGrades.courses(json(#"{"e":10013}"#))
            fatalError("Expired grades session was accepted")
        } catch SchoolGrades.Failure.login {}
        print("Grades term selection, credit parsing, missing scores, and session expiration passed.")
    }

    private static func json(_ value: String) -> Data { Data(value.utf8) }

    private static func expectInvalid(_ action: () throws -> Void) throws {
        do {
            try action()
            fatalError("Invalid grades response was accepted")
        } catch SchoolGrades.Failure.invalid {}
    }
}
