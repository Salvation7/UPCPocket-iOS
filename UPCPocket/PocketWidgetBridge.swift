import Foundation
import WidgetKit

enum PocketWidgetKind: String, CaseIterable {
    case today, week, tasks, power, balance

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "upcpocket", components.host == "widget",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              components.path == components.percentEncodedPath,
              let match = Self.allCases.first(where: { "/"+$0.rawValue == components.path }) else { return nil }
        self = match
    }
    var link: URL { URL(string: "upcpocket://widget/" + rawValue)! }
    var identifier: String { "org.upcpocket.widget." + rawValue }
    var title: String {
        switch self {
        case .today: return "今日课程"
        case .week: return "本周课表"
        case .tasks: return "待办事项"
        case .power: return "宿舍电量"
        case .balance: return "校园卡余额"
        }
    }
    var symbol: String {
        switch self {
        case .today: return "book"
        case .week: return "calendar"
        case .tasks: return "checklist"
        case .power: return "bolt"
        case .balance: return "creditcard"
        }
    }
}

struct PocketWidgetSnapshot: Codable {
    struct Line: Codable {
        let title: String
        let detail: String?
        var day: Date?
        var start: Date?
        var end: Date?
    }
    var updated: Date
    var lines: [Line]
    var coveredDays: [Date] = []
    var total: Int = 0
}

enum PocketWidgetBridge {
    // AltServer can rewrite bundle identifiers. Only use a directory granted by the OS.
    private static var container: URL? {
        let bundle = Bundle.main
        guard var identifier = bundle.bundleIdentifier else { return nil }
        if bundle.bundleURL.pathExtension == "appex", let lastDot = identifier.lastIndex(of: ".") {
            identifier = String(identifier[..<lastDot])
        }
        let original = "group.org.upcpocket.ios.widgets"
        let candidates = [original, "group." + identifier + ".widgets"]
        for candidate in Set(candidates).sorted(by: { $0 == original && $1 != original }) {
            guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            return url
        }
        return nil
    }
    static var available: Bool { container != nil }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 1
        return calendar
    }
    private static func file(_ kind: PocketWidgetKind) -> URL? {
        let name = kind == .week ? PocketWidgetKind.today.rawValue : kind.rawValue
        return container?.appendingPathComponent("widget-v1-" + name + ".json")
    }
    static func read(_ kind: PocketWidgetKind) -> PocketWidgetSnapshot? {
        guard let url = file(kind), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PocketWidgetSnapshot.self, from: data)
    }

#if !POCKET_WIDGET_EXTENSION
    private static func write(_ value: PocketWidgetSnapshot?, to kind: PocketWidgetKind) {
        guard let url = file(kind) else { return }
        do {
            if let value {
                let data = try JSONEncoder().encode(value)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                var file = url
                var settings = URLResourceValues()
                settings.isExcludedFromBackup = true
                try? file.setResourceValues(settings)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch { return }
        WidgetCenter.shared.reloadTimelines(ofKind: kind.identifier)
        if kind == .today { WidgetCenter.shared.reloadTimelines(ofKind: PocketWidgetKind.week.identifier) }
    }
    static func publishTimetable(_ cache: SchoolTimetableCache?) {
        guard let cache else { write(nil, to: .today); return }
        let cal = calendar
        let today = cal.startOfDay(for: Date())
        let lower = cal.date(byAdding: .day, value: -7, to: today)!
        let upper = cal.date(byAdding: .day, value: 14, to: today)!
        var byDay: [Date: SchoolClassWeek] = [:]
        for week in cache.weeks.sorted(by: { $0.fetchedAt < $1.fetchedAt }) {
            for day in week.dates.map({ cal.startOfDay(for: $0) }) where (lower...upper).contains(day) {
                byDay[day] = week
            }
        }
        guard let updated = byDay.values.map(\.fetchedAt).max() else { write(nil, to: .today); return }
        var lines: [PocketWidgetSnapshot.Line] = []
        for day in byDay.keys.sorted() {
            guard let week = byDay[day] else { continue }
            let classes = week.meetings.filter { cal.isDate($0.day, inSameDayAs: day) }.sorted { $0.first < $1.first }
            for item in classes {
                let times = (item.time ?? "").replacingOccurrences(of: "：", with: ":")
                let matches = times.matches(of: #/[0-9]{1,2}:[0-9]{2}/#)
                func date(_ match: String) -> Date? {
                    let parts = match.split(separator: ":").compactMap { Int($0) }
                    guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
                    return cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
                }
                let start = matches.first.flatMap { date(String($0.output)) }
                let end = matches.count == 2 ? date(String(matches[1].output)) : nil
                lines.append(.init(title: String(item.name.prefix(100)),
                                   detail: [item.time ?? item.periodLabel, item.room].compactMap { $0 }.joined(separator: " · "),
                                   day: day, start: start, end: end))
            }
        }
        write(.init(updated: updated, lines: lines, coveredDays: byDay.keys.sorted()), to: .today)
    }
    static func publishTasks(_ pending: [PocketTask]) {
        let lines: [PocketWidgetSnapshot.Line] = pending.prefix(8).map { task in
            .init(title: String(task.title.prefix(100)), detail: nil, day: task.deadline)
        }
        write(.init(updated: Date(), lines: lines, total: pending.count), to: .tasks)
    }
    static func publishPower(amount: String?, updatedAt: Date = Date()) {
        let value = amount.map { PocketWidgetSnapshot(updated: updatedAt, lines: [.init(title: String($0.prefix(32)), detail: nil)]) }
        write(value, to: .power)
    }
    static func publishBalance(totalCents: Int64?, updatedAt: Date = Date()) {
        let value = totalCents.map { cents in
            let money = NSDecimalNumber(decimal: Decimal(cents) / 100)
            let format = NumberFormatter()
            format.locale = Locale(identifier: "zh_CN")
            format.minimumFractionDigits = 2
            format.maximumFractionDigits = 2
            return PocketWidgetSnapshot(updated: updatedAt, lines: [.init(title: "¥" + (format.string(from: money) ?? money.stringValue), detail: nil)])
        }
        write(value, to: .balance)
    }
#endif
}
