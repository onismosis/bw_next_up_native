import Foundation

struct Role: Codable, Identifiable {
  let id: Int
  let name, role, status: String
  let part, instrument: String?
  let mine: Bool
  var description: String { [role, part, instrument].compactMap { $0 }.joined(separator: " · ") }
}

struct Rehearsal: Codable, Identifiable {
  let id: Int
  let start: Double
  var date: Date { Date(timeIntervalSince1970: start) }
}

struct Event: Codable, Identifiable {
  let id: Int
  let day, name: String
  let time: String?
  let start: Double?
  let roles: [Role]
  let rehearsals: [Rehearsal]
  let songs: [String]
  var summary: EventSummary {
    let mine = roles.filter(\.mine)
    return EventSummary(
      id: id, name: name, day: day, time: time, start: start,
      pending: mine.filter { $0.status == "pending" }.count,
      attending: mine.contains { $0.status != "declined" }, rehearsals: rehearsals)
  }
}

struct EventSummary: Codable, Identifiable {
  let id: Int
  let name, day: String
  let time: String?
  let start: Double?
  let pending: Int
  let attending: Bool
  let rehearsals: [Rehearsal]
  var when: String {
    if let start {
      return Date(timeIntervalSince1970: start).formatted(date: .abbreviated, time: .shortened)
    }
    return [day, time].compactMap { $0 }.joined(separator: " · ")
  }
}

struct Agenda: Codable {
  let member: Int
  let events: [Event]
}

struct Cached<Value: Codable>: Codable {
  let account: UUID
  let updated: Date
  let value: Value
}

enum Schedule {
  static func day(_ date: Date = .now) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
  static func needsUnlock(last: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
    guard let last else { return true }
    return last.duration(to: now) >= .seconds(600)
  }
}

enum SharedFiles {
  static let root = FileManager.default.containerURL(
    forSecurityApplicationGroupIdentifier:
      Bundle.main.object(forInfoDictionaryKey: "Group") as? String ?? "")
  static func load<T: Decodable>(_ file: String, as: T.Type) -> T? {
    guard let url = root?.appendingPathComponent(file), let data = try? Data(contentsOf: url) else {
      return nil
    }
    return try? JSONDecoder().decode(T.self, from: data)
  }
  static func write<T: Encodable>(_ value: T, to file: String) throws {
    guard let root else { throw CocoaError(.fileNoSuchFile) }
    try JSONEncoder().encode(value).write(
      to: root.appendingPathComponent(file),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
  static func remove(_ file: String) {
    guard let root else { return }
    try? FileManager.default.removeItem(at: root.appendingPathComponent(file))
  }
}

struct WidgetReader: Codable {
  let account, credential: UUID
}
