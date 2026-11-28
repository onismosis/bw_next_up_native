import Foundation
import LocalAuthentication
import Supabase
import SwiftUI
import UserNotifications
import WidgetKit

struct Blockout: Codable, Identifiable {
  let id: Int
  let start_date, end_date, reason: String
}
struct Notice: Codable, Identifiable {
  let id: Int
  let title, message: String
  let event_id: Int?
}
struct MemberDetails: Codable {
  let blockouts: [Blockout]
  let notices: [Notice]
}

enum MemberError: LocalizedError {
  case message(String)
  var errorDescription: String? {
    switch self {
    case .message(let text): return text
    }
  }
}

@MainActor @Observable final class MemberStore {
  let client: SupabaseClient?
  var account: UUID?
  var agenda: Cached<Agenda>?
  var blockouts: [Blockout] = []
  var notices: [Notice] = []
  var error: String?
  var working = false
  var locked = true
  var lastUnlock: ContinuousClock.Instant?
  var authenticating = false
  var lockEnabled = UserDefaults.standard.bool(forKey: "lock")
  var pushEnabled = UserDefaults.standard.bool(forKey: "push")
  var pendingRoute: URL?
  var token: String? { UserDefaults.standard.string(forKey: "pushToken") }
  private var revision = UUID()

  init() {
    if let raw = Bundle.main.object(forInfoDictionaryKey: "BackendURL") as? String,
      let url = URL(string: raw), url.scheme == "https",
      let key = Bundle.main.object(forInfoDictionaryKey: "PublicKey") as? String, !key.isEmpty
    {
      client = SupabaseClient(supabaseURL: url, supabaseKey: key)
    } else {
      client = nil
    }
    account = client?.auth.currentSession?.user.id
    locked = lockEnabled && account != nil
    if let account, let saved = SharedFiles.load("agenda", as: Cached<Agenda>.self),
      saved.account == account
    {
      agenda = saved
      if let details = SharedFiles.load("details", as: Cached<MemberDetails>.self),
        details.account == account
      {
        blockouts = details.value.blockouts
        notices = details.value.notices
      }
    } else {
      Self.clearCache()
    }
  }

  static func clearCache() {
    for file in ["reader", "summary", "agenda", "details"] { SharedFiles.remove(file) }
    WidgetCenter.shared.reloadAllTimelines()
  }

  func perform(_ operation: @escaping () async throws -> Void) {
    guard !working else { return }
    working = true
    Task {
      defer { working = false }
      do { try await operation() } catch { self.error = error.localizedDescription }
    }
  }

  func login(_ provider: Provider) async throws {
    guard let client else {
      throw MemberError.message(
        "Configure the Supabase URL and public key in Config/Local.xcconfig.")
    }
    let session = try await client.auth.signInWithOAuth(
      provider: provider, redirectTo: URL(string: "bwnextup://auth/callback"))
    Self.clearCache()
    account = session.user.id
    locked = lockEnabled
    if !locked { try await refresh() }
  }

  func refresh() async throws {
    guard let account, let client, !locked else { return }
    let ticket = UUID()
    revision = ticket
    let result: Agenda? = try await client.rpc(
      "member_agenda", params: ["local_day": Schedule.day()]
    ).execute().value
    guard account == self.account, revision == ticket else { return }
    guard let result else {
      throw MemberError.message("Your login is missing a volunteer profile.")
    }
    let cached = Cached(account: account, updated: .now, value: result)
    agenda = cached
    try SharedFiles.write(cached, to: "agenda")
    try SharedFiles.write(
      Cached(account: account, updated: cached.updated, value: result.events.map(\.summary)),
      to: "summary")
    if SharedFiles.load("reader", as: WidgetReader.self)?.account != account {
      let credential: UUID = try await client.rpc("issue_widget_reader").execute().value
      guard account == self.account, ticket == revision else { return }
      try SharedFiles.write(WidgetReader(account: account, credential: credential), to: "reader")
    }
    WidgetCenter.shared.reloadAllTimelines()
    let absences: [Blockout] = try await client.from("blockouts").select(
      "id,start_date,end_date,reason"
    ).eq("volunteer_id", value: result.member).order("start_date").execute().value
    let inbox: [Notice] = try await client.from("notification_log").select(
      "id,title,message,event_id"
    ).eq("volunteer_id", value: result.member).order("created_at", ascending: false).limit(50)
      .execute().value
    guard account == self.account, ticket == revision else { return }
    blockouts = absences
    notices = inbox
    try SharedFiles.write(
      Cached(
        account: account, updated: .now, value: MemberDetails(blockouts: absences, notices: inbox)),
      to: "details")
  }

  func unlock(changingSetting: Bool = false) async {
    guard !authenticating else { return }
    authenticating = true
    defer { authenticating = false }
    do {
      let allowed = try await LAContext().evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: "Unlock BW Next Up")
      guard allowed else { return }
      lastUnlock = .now
      locked = false
      if changingSetting {
        lockEnabled.toggle()
        UserDefaults.standard.set(lockEnabled, forKey: "lock")
      }
      try await refresh()
    } catch { self.error = error.localizedDescription }
  }

  func checkLock() {
    if lockEnabled
      && Schedule.needsUnlock(last: lastUnlock, now: .now)
    {
      locked = true
    }
  }

  func setRegistration(_ token: String, enabled: Bool) async throws {
    struct Registration: Encodable {
      let device_token: String
      let development, enabled: Bool
    }
    let development =
      Bundle.main.object(forInfoDictionaryKey: "PushEnvironment") as? String == "development"
    try await client?.rpc(
      "configure_ios_push",
      params: Registration(device_token: token, development: development, enabled: enabled)
    ).execute()
  }

  func receivedToken(_ newToken: String) async throws {
    guard account != nil, pushEnabled else { return }
    if let token, token != newToken { try await setRegistration(token, enabled: false) }
    try await setRegistration(newToken, enabled: true)
    UserDefaults.standard.set(newToken, forKey: "pushToken")
  }

  func togglePush() async throws {
    if pushEnabled {
      if let token { try await setRegistration(token, enabled: false) }
      pushEnabled = false
    } else {
      guard
        try await UNUserNotificationCenter.current().requestAuthorization(options: [
          .badge, .sound, .alert,
        ])
      else {
        throw MemberError.message(
          "Allow notifications for BW Next Up in iPhone Settings to receive reminders.")
      }
      pushEnabled = true
      UIApplication.shared.registerForRemoteNotifications()
    }
    UserDefaults.standard.set(pushEnabled, forKey: "push")
  }

  func logout() async throws {
    if pushEnabled, let token { try await setRegistration(token, enabled: false) }
    if let reader = SharedFiles.load("reader", as: WidgetReader.self) {
      try await client?.rpc("revoke_widget_reader", params: ["reader": reader.credential]).execute()
    }
    resetAccount()
    try await client?.auth.signOut(scope: .local)
  }

  func resetAccount() {
    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    Self.clearCache()
    revision = UUID()
    account = nil
    agenda = nil
    notices = []
    blockouts = []
    pendingRoute = nil
    lastUnlock = nil
    locked = false
    pushEnabled = false
    UserDefaults.standard.set(false, forKey: "push")
  }

  func rsvp(_ id: Int, answer: String, reason: String) async throws {
    struct Response: Encodable {
      let assignment: Int
      let answer, reason: String
      let member_zone = TimeZone.current.identifier
    }
    try await client?.rpc(
      "member_rsvp", params: Response(assignment: id, answer: answer, reason: reason)
    ).execute()
    try await refresh()
  }

  func saveBlockout(id: Int?, from: Date, to: Date, reason: String) async throws {
    guard let client, let member = agenda?.value.member else { return }
    struct Dates: Encodable {
      let volunteer_id: Int
      let start_date, end_date, reason: String
    }
    let dates = Dates(
      volunteer_id: member, start_date: Schedule.day(from), end_date: Schedule.day(to),
      reason: reason)
    let table = client.from("blockouts")
    let query = try id.map { try table.update(dates).eq("id", value: $0) } ?? table.insert(dates)
    _ = try await query.select("id").single().execute()
    try await refresh()
  }
}
