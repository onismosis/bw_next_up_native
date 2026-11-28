import Foundation

// Run from the repository root with the command in README.md.
@main struct ScheduleChecks {
  static func main() throws {
    let start = ContinuousClock.now
    precondition(Schedule.needsUnlock(last: nil, now: start))
    precondition(!Schedule.needsUnlock(last: start, now: start.advanced(by: .milliseconds(599999))))
    precondition(Schedule.needsUnlock(last: start, now: start.advanced(by: .seconds(600))))
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/member-agenda.json"))
    let agenda = try JSONDecoder().decode(Agenda.self, from: data)
    precondition(agenda.events.count == 2)
    let first = agenda.events[0].summary
    precondition(first.rehearsals.count == 1 && first.attending && first.pending == 2)
    let second = agenda.events[1].summary
    precondition(!second.attending && second.pending == 0 && second.start == nil)
    precondition(second.when == "2026-11-29")
    print("Schedule fixture and ten-minute app lock checks passed.")
  }
}
