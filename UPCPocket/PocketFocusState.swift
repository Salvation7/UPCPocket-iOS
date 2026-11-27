import Foundation

enum FocusPhase: String, Codable, CaseIterable {
    case study, shortBreak, longBreak

    var title: String {
        switch self {
        case .study: return "专注"
        case .shortBreak: return "短休息"
        case .longBreak: return "长休息"
        }
    }
}

enum FocusPreset: String, Codable, CaseIterable {
    case classic, deep, endurance

    var title: String {
        switch self {
        case .classic: return "经典 25/5"
        case .deep: return "深度 50/10"
        case .endurance: return "长跑 90/15"
        }
    }

    var durations: (study: Int, shortBreak: Int, longBreak: Int, every: Int) {
        switch self {
        case .classic: return (25, 5, 15, 4)
        case .deep: return (50, 10, 20, 3)
        case .endurance: return (90, 15, 30, 2)
        }
    }

    func seconds(for phase: FocusPhase) -> TimeInterval {
        switch phase {
        case .study: return TimeInterval(durations.study * 60)
        case .shortBreak: return TimeInterval(durations.shortBreak * 60)
        case .longBreak: return TimeInterval(durations.longBreak * 60)
        }
    }
}

struct FocusInterval: Codable {
    let startedAt: Date
    var remaining: TimeInterval
    var runningSince: Date?

    init(start: Date, length: TimeInterval) {
        startedAt = start
        remaining = length
        runningSince = start
    }

    var extra: TimeInterval?

    var end: Date? { runningSince?.addingTimeInterval(remaining) }

    func remaining(at now: Date) -> TimeInterval {
        guard let runningSince else { return remaining }
        return max(0, remaining - max(0, now.timeIntervalSince(runningSince)))
    }
}

struct FocusRecord: Identifiable, Codable {
    var id = UUID()
    let phase: FocusPhase
    let startedAt: Date
    let endedAt: Date
    let seconds: Int
    let completed: Bool
    var tag: String?
    var manual: Bool?
}

struct PocketFocusState: Codable {
    var preset: FocusPreset = .classic
    var phase: FocusPhase = .study
    var round = 0
    var automaticBreak = true
    var alertsEnabled = false
    var interval: FocusInterval?
    var records: [FocusRecord] = []

    var selectedTag: String?
    var tags: [String]?
    var customMinutes: [String: Int]?
    var longBreakEvery: Int?
    var automaticFocus: Bool?
    func duration(_ phase: FocusPhase) -> TimeInterval {
        if let minutes = customMinutes?[phase.rawValue], (1...240).contains(minutes) { return Double(minutes * 60) }
        return preset.seconds(for: phase)
    }
    var length: TimeInterval { duration(phase) + (interval?.extra ?? 0) }
    var nextBreak: FocusPhase { round + 1 >= (longBreakEvery ?? preset.durations.every) ? .longBreak : .shortBreak }

    mutating func start(at now: Date) -> Bool {
        guard interval?.runningSince == nil else { return false }
        if interval != nil { interval?.runningSince = now }
        else { interval = FocusInterval(start: now, length: length) }
        return true
    }

    mutating func pause(at now: Date) -> Bool {
        if catchUp(at: now) { return true }
        guard var current = interval, current.runningSince != nil else { return false }
        current.remaining = current.remaining(at: now)
        current.runningSince = nil
        interval = current
        return true
    }

    mutating func recordEnd(at now: Date, completed: Bool) {
        guard let interval else { return }
        let seconds = completed ? Int(length) : Int(length - interval.remaining(at: now))
        records.insert(FocusRecord(phase: phase, startedAt: interval.startedAt, endedAt: now,
                                   seconds: max(0, seconds), completed: completed, tag: phase == .study ? selectedTag : nil), at: 0)
        self.interval = nil
        switch phase {
        case .study:
            if completed {
                phase = nextBreak
                round += 1
                if automaticBreak { self.interval = FocusInterval(start: now, length: length) }
            }
        case .shortBreak, .longBreak:
            if phase == .longBreak { round = 0 }
            phase = .study
            if completed && automaticFocus == true { self.interval = FocusInterval(start: now, length: length) }
        }
    }

    // A sleep or process restart can span both a study session and its automatic
    // break. Each is credited only through its original deadline.
    mutating func catchUp(at now: Date) -> Bool {
        guard let end = interval?.end, end <= now else { return false }
        recordEnd(at: end, completed: true)
        // Reconcile an already-running pair. Further unattended cycles start on return.
        if let nextEnd = interval?.end, nextEnd <= now {
            recordEnd(at: nextEnd, completed: true)
            if interval != nil { interval = FocusInterval(start: now, length: duration(phase)) }
        }
        return true
    }
}

enum FocusStatistics {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        value.firstWeekday = 2
        return value
    }
    static func day(_ date: Date) -> Date {
        let cal = calendar
        let midnight = cal.startOfDay(for: date)
        return cal.component(.hour, from: date) < 4 ? (cal.date(byAdding: .day, value: -1, to: midnight) ?? midnight) : midnight
    }
    static func total(_ records: [FocusRecord]) -> String {
        let studies = records.filter { $0.phase == .study }
        return "\(studies.reduce(0) { $0 + $1.seconds } / 60) 分钟 · \(studies.filter(\.completed).count) 个番茄"
    }
}
