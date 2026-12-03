import Foundation
import CoreFoundation

enum SchoolGrades {
    static let page = URL(string: "https://app.upc.edu.cn/site/score/index")!
    static let login = URL(string: "https://cas.upc.edu.cn/cas/login?service=https://app.upc.edu.cn/a_upc/api/cas/login?redirect=https%3A%2F%2Fapp.upc.edu.cn%2Fsite%2Fscore%2Findex&from=wap&noAutoRedirect=1")!
    static let indexPath = "/score/wap/default/get-index"
    static let gradesPath = "/score/wap/default/get-data"

    enum Failure: Error { case login, invalid, unavailable }

    struct Term: Hashable {
        let year: String
        let term: String
        var label: String { "\(year) · 第\(term)学期" }
        var form: [(String, String)] { [("year", year), ("xq", term), ("kcmc", "")] }
    }

    struct Index {
        let terms: [Term]
        let current: Term?
    }

    struct Course: Identifiable {
        let id: Int
        let name: String
        let score: String?
        let credits: Decimal?
        let nature: String?
        let exam: String?
    }

    static func isPage(_ url: URL) -> Bool { url.path == page.path }

    static func index(_ response: Data) throws -> Index {
        let body = try payload(response)
        guard let list = body["terms"] as? [[String: Any]], (1...200).contains(list.count) else { throw Failure.invalid }
        let terms = try list.map { try parseTerm($0, field: "term") }
        guard Set(terms).count == terms.count else { throw Failure.invalid }
        guard let raw = body["params"], !(raw is NSNull) else { return Index(terms: terms, current: nil) }
        guard let parameters = raw as? [String: Any] else { throw Failure.invalid }
        guard let year = try text(parameters, key: "year"), let number = try text(parameters, key: "xq") else {
            return Index(terms: terms, current: nil)
        }
        let current = Term(year: year, term: number)
        guard terms.contains(current) else { throw Failure.invalid }
        return Index(terms: terms, current: current)
    }

    static func courses(_ response: Data) throws -> [Course] {
        let body = try payload(response)
        guard let list = body["list"] as? [[String: Any]], list.count <= 5_000 else { throw Failure.invalid }
        return try list.enumerated().map { offset, row in
            guard let name = try text(row, key: "kcmc", required: true) else { throw Failure.invalid }
            let rawCredits = try text(row, key: "xf")
            let credits = rawCredits.flatMap { text -> Decimal? in
                guard let number = Double(text), number.isFinite, number >= 0 else { return nil }
                return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
            }
            return Course(id: offset, name: name, score: try text(row, key: "kccj", required: true),
                          credits: credits,
                          nature: try text(row, key: "kclx", required: true), exam: try text(row, key: "exame_type"))
        }
    }

    private static func parseTerm(_ item: [String: Any], field: String) throws -> Term {
        guard let year = try text(item, key: "year", required: true),
              let number = try text(item, key: field, required: true),
              [year, number].allSatisfy({ $0.utf16.count <= 64 && !$0.contains("|") &&
                  $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { throw Failure.invalid }
        return Term(year: year, term: number)
    }

    private static func payload(_ response: Data) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let code = try text(root, key: "e", required: true).flatMap(Int.init) else { throw Failure.invalid }
        if code == 10013 { throw Failure.login }
        guard code == 0 else { throw Failure.unavailable }
        guard let body = root["d"] as? [String: Any] else { throw Failure.invalid }
        return body
    }

    private static func text(_ item: [String: Any], key: String, required: Bool = false) throws -> String? {
        guard let value = item[key] else {
            if required { throw Failure.invalid }
            return nil
        }
        if value is NSNull { return nil }
        let valueText: String
        if let string = value as? String { valueText = string }
        else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { valueText = number.stringValue }
        else { throw Failure.invalid }
        let trimmed = valueText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
