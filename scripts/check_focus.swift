import Foundation

@main
struct CheckFocus {
    static func main() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let hoursLater = start.addingTimeInterval(8 * 3600)

        var running = PocketFocusState()
        precondition(running.start(at: start))
        var restored = try reload(running)
        precondition(restored.catchUp(at: hoursLater))
        let studyEnd = start.addingTimeInterval(25 * 60)
        let breakEnd = studyEnd.addingTimeInterval(5 * 60)
        precondition(restored.records.map(\.phase) == [.shortBreak, .study])
        precondition(restored.records.map(\.seconds) == [300, 1500])
        precondition(restored.records.map(\.startedAt) == [studyEnd, start])
        precondition(restored.records.map(\.endedAt) == [breakEnd, studyEnd])
        precondition(restored.records.allSatisfy(\.completed))
        precondition(restored.interval == nil && restored.phase == .study && restored.round == 1)

        let recordedIDs = restored.records.map(\.id)
        restored = try reload(restored)
        precondition(!restored.catchUp(at: hoursLater.addingTimeInterval(3600)))
        precondition(restored.records.map(\.id) == recordedIDs)

        var paused = PocketFocusState()
        precondition(paused.start(at: start))
        precondition(paused.pause(at: start.addingTimeInterval(180)))
        paused = try reload(paused)
        precondition(paused.interval?.end == nil)
        precondition(paused.interval?.remaining(at: hoursLater) == 1320)
        precondition(!paused.catchUp(at: hoursLater) && paused.records.isEmpty)
        precondition(paused.start(at: hoursLater))
        precondition(paused.interval?.end == hoursLater.addingTimeInterval(1320))
        paused.recordEnd(at: hoursLater.addingTimeInterval(15), completed: false)
        precondition(paused.records.count == 1 && paused.records[0].seconds == 195)
        print("Focus timer passed relaunch, catch-up and pause/resume checks.")
    }

    private static func reload(_ state: PocketFocusState) throws -> PocketFocusState {
        try JSONDecoder().decode(PocketFocusState.self, from: JSONEncoder().encode(state))
    }
}
