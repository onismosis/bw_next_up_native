import SwiftUI
import UIKit
import UserNotifications

final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  @MainActor static let store = MemberStore()
  private var privacyWindow: UIWindow?

  @objc private func coverScene(_ notification: Notification) {
    guard let scene = notification.object as? UIWindowScene, privacyWindow == nil else { return }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.rootViewController?.view.backgroundColor = .systemBackground
    window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
    window.isHidden = false
    privacyWindow = window
  }

  @objc private func uncoverScene(_ notification: Notification) {
    Self.store.checkLock()
    privacyWindow?.isHidden = true
    privacyWindow = nil
  }
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    NotificationCenter.default.addObserver(
      self, selector: #selector(coverScene(_:)),
      name: UIScene.willDeactivateNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(uncoverScene(_:)),
      name: UIScene.didActivateNotification, object: nil)
    UNUserNotificationCenter.current().delegate = self
    return true
  }
  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
  ) {
    let hex = token.map { String(format: "%02x", $0) }.joined()
    Task { @MainActor in
      do { try await Self.store.receivedToken(hex) } catch {
        Self.store.error = error.localizedDescription
      }
    }
  }
  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    Task { @MainActor in Self.store.error = error.localizedDescription }
  }
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    guard let id = response.notification.request.content.userInfo["event"] as? Int else { return }
    await MainActor.run { Self.store.pendingRoute = URL(string: "bwnextup://event/\(id)") }
  }
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    try? await Self.store.refresh()
    return [.banner, .sound]
  }
}

@main struct BWNextUp: App {
  @UIApplicationDelegateAdaptor(PushDelegate.self) var delegate
  @State private var store = PushDelegate.store
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      Group {
        if store.account == nil {
          VStack(spacing: 20) {
            Image(systemName: "music.note.list").font(.largeTitle)
            Text("BW Next Up").font(.largeTitle.bold())
            Text("Builders Worship").foregroundStyle(.secondary)
            Button("Continue with Apple") { store.perform { try await store.login(.apple) } }
              .buttonStyle(.borderedProminent)
            Button("Continue with Google") { store.perform { try await store.login(.google) } }
          }.disabled(store.working)
        } else if store.locked {
          Button("Unlock BW Next Up", systemImage: "faceid") { Task { await store.unlock() } }
            .buttonStyle(.borderedProminent)
        } else {
          MemberTabs(store: store)
        }
      }
      .tint(Color("BuildersAccent"))
      .overlay { if phase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
      .task {
        guard let client = store.client else { return }
        for await (event, _) in client.auth.authStateChanges {
          if event == .signedOut { store.resetAccount() }
        }
      }
      .onOpenURL {
        if ["event", "pending", "schedule"].contains($0.host ?? "") { store.pendingRoute = $0 }
      }
      .onChange(of: phase, initial: true) { _, phase in
        guard phase == .active, store.account != nil else { return }
        store.checkLock()
        if store.pushEnabled { UIApplication.shared.registerForRemoteNotifications() }
        if !store.locked {
          Task {
            do { try await store.refresh() } catch { store.error = error.localizedDescription }
          }
        }
      }
      .alert(
        "BW Next Up",
        isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
      ) {
        Button("OK") { store.error = nil }
      } message: {
        Text(store.error ?? "")
      }
    }
  }
}

struct MemberTabs: View {
  @Environment(\.scenePhase) private var phase
  @Bindable var store: MemberStore
  @State private var tab = 0
  @State private var path: [Int] = []
  @State private var pendingOnly = false
  var events: [Event] { store.agenda?.value.events.filter { $0.day >= Schedule.day() } ?? [] }
  var body: some View {
    TabView(selection: $tab) {
      Tab("Schedule", systemImage: "calendar", value: 0) {
        NavigationStack(path: $path) {
          List {
            if let updated = store.agenda?.updated {
              Text("Updated \(updated.formatted())").font(.caption).foregroundStyle(.secondary)
            }
            let pending = events.filter { $0.summary.pending > 0 }
            if !pending.isEmpty || pendingOnly {
              Section("Pending RSVPs") {
                ForEach(pending) { event in
                  NavigationLink(value: event.id) {
                    LabeledContent(event.name, value: "\(event.summary.pending) pending")
                  }
                }
                if pending.isEmpty { Text("You’re all caught up.") }
              }
            }
            if !pendingOnly {
              Section("Upcoming") {
                ForEach(agendaRows) { row in
                  NavigationLink(value: row.event.id) {
                    VStack(alignment: .leading) {
                      Text(row.title).font(.headline)
                      Text(row.subtitle).foregroundStyle(.secondary)
                    }
                  }
                }
                if agendaRows.isEmpty { Text("No upcoming assignments.") }
              }
            }
          }
          .navigationTitle(pendingOnly ? "Pending RSVPs" : "My Schedule")
          .toolbar { if pendingOnly { Button("All events") { pendingOnly = false } } }
          .navigationDestination(for: Int.self) { id in
            if let event = events.first(where: { $0.id == id }) {
              EventDetail(event: event, store: store)
            } else {
              ContentUnavailableView(
                "Event unavailable", systemImage: "calendar.badge.exclamationmark",
                description: Text("It may have been canceled or removed from your schedule."))
            }
          }
          .refreshable {
            do { try await store.refresh() } catch { store.error = error.localizedDescription }
          }
        }
      }
      Tab("Availability", systemImage: "calendar.badge.minus", value: 1) {
        Availability(store: store)
      }
      Tab("Settings", systemImage: "gearshape", value: 2) {
        NavigationStack {
          Form {
            Section("Preferences") {
              Button {
                Task { await store.unlock(changingSetting: true) }
              } label: {
                LabeledContent("Device lock", value: store.lockEnabled ? "On · 10 minutes" : "Off")
              }
              Button {
                store.perform { try await store.togglePush() }
              } label: {
                LabeledContent("Push alerts and reminders", value: store.pushEnabled ? "On" : "Off")
              }
            }
            Section("Notifications") {
              ForEach(store.notices) { n in
                Button {
                  if let id = n.event_id {
                    tab = 0
                    path = [id]
                  }
                } label: {
                  VStack(alignment: .leading) {
                    Text(n.title).bold()
                    Text(n.message)
                  }
                }
              }
              if store.notices.isEmpty { Text("No notifications.") }
            }
            Button("Sign out", role: .destructive) { store.perform { try await store.logout() } }
          }.navigationTitle("Settings")
        }
      }
    }.disabled(store.working)
      .onChange(of: store.pendingRoute, initial: true) { _, _ in openPendingRoute() }
      .onChange(of: phase) { _, _ in openPendingRoute() }
  }

  private func openPendingRoute() {
    guard phase == .active, let url = store.pendingRoute else { return }
    store.checkLock()
    guard !store.locked else { return }
    tab = 0
    pendingOnly = url.host == "pending"
    path = url.host == "event" ? Int(url.lastPathComponent).map { [$0] } ?? [] : []
    store.pendingRoute = nil
  }

  private struct Row: Identifiable {
    let id: String, title: String, subtitle: String, sort: Date
    let event: Event
  }
  private var agendaRows: [Row] {
    let now = Date.now
    return events.flatMap { event -> [Row] in
      let summary = event.summary
      let date = summary.start.map(Date.init(timeIntervalSince1970:)) ?? parseDay(event.day)
      var rows = [
        Row(id: "e\(event.id)", title: event.name, subtitle: summary.when, sort: date, event: event)
      ]
      if summary.attending {
        rows += event.rehearsals.filter { $0.date >= now }.map {
          Row(
            id: "r\($0.id)", title: "Rehearsal · \(event.name)", subtitle: $0.date.formatted(),
            sort: $0.date, event: event)
        }
      }
      return rows
    }.sorted { ($0.sort, $0.id) < ($1.sort, $1.id) }
  }
}

func parseDay(_ value: String) -> Date {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = "yyyy-MM-dd"
  return formatter.date(from: value) ?? .now
}

private struct EventDetail: View {
  let event: Event
  let store: MemberStore
  @State private var declining: Int?
  @State private var reason = ""
  var body: some View {
    List {
      Text(event.summary.when)
      Section("Your assignments") {
        ForEach(event.roles.filter(\.mine)) { role in
          VStack(alignment: .leading, spacing: 8) {
            Text(role.description).bold()
            Label(
              role.status.capitalized,
              systemImage: role.status == "accepted"
                ? "checkmark.circle" : role.status == "declined" ? "xmark.circle" : "clock")
            HStack {
              if role.status != "accepted" {
                Button("Accept") {
                  store.perform { try await store.rsvp(role.id, answer: "accepted", reason: "") }
                }
              }
              if role.status != "declined" {
                Button("Decline", role: .destructive) {
                  reason = ""
                  declining = role.id
                }
              }
            }.buttonStyle(.bordered)
          }
        }
      }
      Section("Rehearsals") {
        ForEach(event.rehearsals) { Text($0.date.formatted()) }
        if event.rehearsals.isEmpty { Text("None scheduled.") }
      }
      Section("Roster") { ForEach(event.roles) { LabeledContent($0.name, value: $0.description) } }
      Section("Songs") {
        ForEach(Array(event.songs.enumerated()), id: \.offset) { Text($0.element) }
      }
    }.navigationTitle(event.name)
      .alert(
        "Decline assignment?",
        isPresented: Binding(get: { declining != nil }, set: { if !$0 { declining = nil } })
      ) {
        TextField("Reason (optional)", text: $reason)
        Button("Decline", role: .destructive) {
          if let id = declining {
            store.perform { try await store.rsvp(id, answer: "declined", reason: reason) }
          }
        }
        Button("Cancel", role: .cancel) {}
      }
  }
}
