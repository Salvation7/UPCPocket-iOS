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
}

struct PocketFocusState: Codable {
    var preset: FocusPreset = .classic
    var phase: FocusPhase = .study
    var round = 0
    var automaticBreak = true
    var alertsEnabled = false
    var interval: FocusInterval?
    var records: [FocusRecord] = []

    var length: TimeInterval { preset.seconds(for: phase) }
    var nextBreak: FocusPhase { round + 1 >= preset.durations.every ? .longBreak : .shortBreak }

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
                                   seconds: max(0, seconds), completed: completed), at: 0)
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
        }
    }

    // A sleep or process restart can span both a study session and its automatic
    // break. Each is credited only through its original deadline.
    mutating func catchUp(at now: Date) -> Bool {
        guard let end = interval?.end, end <= now else { return false }
        recordEnd(at: end, completed: true)
        if let breakEnd = interval?.end, breakEnd <= now { recordEnd(at: breakEnd, completed: true) }
        return true
    }
}
