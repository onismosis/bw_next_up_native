import SwiftUI
import WidgetKit

private enum Kind: String, CaseIterable {
  case rehearsal, events, pending
  var title: String {
    switch self {
    case .rehearsal: "Next Rehearsal"
    case .events: "Upcoming Events"
    case .pending: "Pending RSVPs"
    }
  }
  var symbol: String {
    switch self {
    case .rehearsal: "music.note"
    case .events: "calendar"
    case .pending: "envelope.open"
    }
  }
}

private struct Entry: TimelineEntry {
  let date: Date
  let snapshot: Cached<[EventSummary]>?
}

private struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry {
    Entry(
      date: .now,
      snapshot: Cached(
        account: UUID(), updated: .now,
        value: [
          EventSummary(
            id: 1, name: "Sunday Worship", day: Schedule.day(), time: nil,
            start: Date.now.addingTimeInterval(7200).timeIntervalSince1970,
            pending: 1, attending: true,
            rehearsals: [
              Rehearsal(id: 1, start: Date.now.addingTimeInterval(3600).timeIntervalSince1970)
            ])
        ]))
  }
  func cached() -> Entry {
    Entry(date: .now, snapshot: SharedFiles.load("summary", as: Cached<[EventSummary]>.self))
  }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : cached())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    Task {
      var entry = cached()
      if let reader = SharedFiles.load("reader", as: WidgetReader.self),
        let raw = Bundle.main.object(forInfoDictionaryKey: "BackendURL") as? String,
        let url = URL(string: raw),
        let key = Bundle.main.object(forInfoDictionaryKey: "PublicKey") as? String
      {
        var request = URLRequest(url: url.appendingPathComponent("rest/v1/rpc/widget_schedule"))
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode([
          "reader": reader.credential.uuidString, "local_day": Schedule.day(),
        ])
        if let (data, response) = try? await URLSession.shared.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let events = try? JSONDecoder().decode([EventSummary].self, from: data),
          SharedFiles.load("reader", as: WidgetReader.self)?.credential == reader.credential
        {
          // Only the app writes the shared snapshot, so an extension response cannot resurrect a signed-out account.
          entry = Entry(
            date: .now, snapshot: Cached(account: reader.account, updated: .now, value: events))
        } else {
          entry = cached()
        }
      }
      let now = Date.now
      let tomorrow = Calendar.current.startOfDay(
        for: Calendar.current.date(byAdding: .day, value: 1, to: now)!)
      let boundaries = (entry.snapshot?.value ?? []).flatMap { event in
        event.rehearsals.map(\.date)
          + [event.start.map(Date.init(timeIntervalSince1970:))].compactMap { $0 }
      }
      let dates = Set(
        boundaries.map { $0.addingTimeInterval(1) }.filter { $0 > now && $0 < tomorrow } + [
          tomorrow
        ])
      let entries = [entry] + dates.sorted().map { Entry(date: $0, snapshot: entry.snapshot) }
      completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3600))))
    }
  }
}

private struct ScheduleWidgetView: View {
  let kind: Kind
  let entry: Entry
  @Environment(\.widgetFamily) var family
  var events: [EventSummary] {
    (entry.snapshot?.value ?? []).filter { $0.day >= Schedule.day(entry.date) }
  }
  var upcoming: [EventSummary] {
    events.filter {
      $0.attending && ($0.start ?? .greatestFiniteMagnitude) >= entry.date.timeIntervalSince1970
    }
  }
  var rehearsals: [(EventSummary, Rehearsal)] {
    events.filter(\.attending).flatMap { e in e.rehearsals.map { (e, $0) } }.filter {
      $0.1.date >= entry.date
    }.sorted { $0.1.start < $1.1.start }
  }
  var destination: URL? {
    if kind == .pending { return URL(string: "bwnextup://pending") }
    let event = kind == .rehearsal ? rehearsals.first?.0 : upcoming.first
    return URL(string: event.map { "bwnextup://event/\($0.id)" } ?? "bwnextup://schedule")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Label(kind.title, systemImage: kind.symbol).font(.caption.bold()).foregroundStyle(.secondary)
      if let snapshot = entry.snapshot {
        Group {
          switch kind {
          case .rehearsal:
            if let (event, rehearsal) = rehearsals.first {
              Text(event.name).font(.headline)
              Text(rehearsal.date.formatted(date: .abbreviated, time: .shortened))
            } else {
              Text("No rehearsals scheduled")
            }
          case .events:
            ForEach(Array(upcoming.prefix(family == .systemSmall ? 1 : 2))) { event in
              let label = VStack(alignment: .leading) {
                Text(event.name).bold()
                Text(event.when).font(.caption)
              }
              if family == .systemMedium, let link = URL(string: "bwnextup://event/\(event.id)") {
                Link(destination: link) { label }
              } else {
                label
              }
            }
            if upcoming.isEmpty { Text("No upcoming events") }
          case .pending:
            Text("\(events.reduce(0) { $0+$1.pending })").font(.largeTitle.bold())
            Text(events.first(where: { $0.pending > 0 })?.name ?? "You’re all caught up")
          }
        }.privacySensitive()
        if entry.date.timeIntervalSince(snapshot.updated) > 3600 {
          Text("Updated \(snapshot.updated,style:.relative) ago").font(.caption2).foregroundStyle(
            .secondary)
        }
      } else {
        Text("Open BW Next Up to sign in.")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .widgetURL(destination)
    .containerBackground(.background, for: .widget)
  }
}

private struct ScheduleWidget: Widget {
  let kind: Kind
  init() { kind = .events }
  init(kind: Kind) { self.kind = kind }
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind.rawValue, provider: Provider()) {
      ScheduleWidgetView(kind: kind, entry: $0)
    }
    .configurationDisplayName(kind.title)
    .description("View your worship team schedule.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
@main struct ScheduleWidgets: WidgetBundle {
  var body: some Widget {
    ScheduleWidget(kind: .rehearsal)
    ScheduleWidget(kind: .events)
    ScheduleWidget(kind: .pending)
  }
}
