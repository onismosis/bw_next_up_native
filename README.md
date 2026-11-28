# BW Next Up for iPhone

BW Next Up gives Builders Worship members their roster, rehearsals, RSVPs and availability on iOS 26 and later. Leaders schedule services and rehearsals in the companion web app. Both clients use the same Supabase accounts and database.

## Run the app

1. Open `BWNextUp.xcodeproj` in Xcode 26 or later. Select the **BWNextUp** scheme. The project includes its WidgetKit extension and pins the Supabase Swift SDK.
2. Set the Apple development team for both targets. The default app ID is `church.builders.nextup`, the extension is `church.builders.nextup.widgets`, and both share `group.church.builders.nextup`. Register those identifiers or change `APP_ID` in `project.yml` and regenerate with `xcodegen generate`. Enable Push Notifications for the app and App Groups for both targets.
3. Set the public client configuration in the ignored `Config/Local.xcconfig`. The empty build-setting expansion keeps Xcode from reading the URL as a comment.

   ```xcconfig
   SUPABASE_URL = https:/$()/YOUR_PROJECT.supabase.co
   SUPABASE_PUBLIC_KEY = YOUR_PUBLISHABLE_OR_ANON_KEY
   ```

4. In the same Supabase project as the web app, enable its existing Google and Apple OAuth providers and allow the exact redirect URL `bwnextup://auth/callback`. Sign in with an existing member account.
5. Enable push and the optional device lock in Settings. Add **Next Rehearsal**, **Upcoming Events** or **Pending RSVPs** from the iPhone Home Screen widget gallery.

## Backend deployment

The web roster editor and APNs worker live in the [BW Next Up web repository](https://github.com/onismosis/bw_next_up). A leader can open a web roster event and choose **Edit event time** or **Manage rehearsals**. Event and rehearsal times use America/Toronto.

Set Edge Function secrets `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_PRIVATE_KEY` (the Apple .p8 signing key), `APNS_BUNDLE_ID` (the app ID), and a random `IOS_WORKER_SECRET`. Deploy from the web repo with `supabase functions deploy ios-push --no-verify-jwt`. The function checks the worker secret before accessing its service-role client.

Enable Supabase Cron, Vault and pg_net. Store the full function URL as `ios_worker_url` and the matching worker secret as `ios_worker_secret` in Vault. Run `supabase/ops/schedule-ios-push.sql` to install the minute job. Check Cron run history, function logs, and unfinished rows in `ios_deliveries` during the pilot. A reminder becomes eligible 24 hours before its start and has a one-hour catch-up window. Each claim checks the current time, member assignments and event or rehearsal start. APNs delivery and WidgetKit refresh timing depend on the device and platform.

## Android handoff

The shared contract is the authenticated `member_agenda(local_day)` RPC. `Tests/member-agenda.json` is a portable example for Swift and Kotlin clients. Event dates are local calendar strings, timed starts are Unix seconds, and each RSVP belongs to an assignment ID. A rehearsal inherits the parent roster. Display it once for a member with multiple roles. Use `member_rsvp(assignment, answer, reason)` for writes. Widgets use a revocable credential restricted to the smaller `widget_schedule` projection.

Carry the Schedule, Availability and Settings navigation into Compose. Use the existing Builders green (#4B6538), system typography, semantic backgrounds and text-plus-symbol response states. SwiftUI supplies the iOS navigation and Liquid Glass surfaces. Device authentication gates app content on cold launch and after ten minutes since the last successful authentication when returning to the app.

## Verification and pilot

- Compile the portable checks from the native repository root with `swiftc Shared/Schedule.swift Tests/ScheduleChecks.swift -o /tmp/bw-schedule-checks && /tmp/bw-schedule-checks`.
- Build the actual app and embedded extension using `xcodebuild -project BWNextUp.xcodeproj -scheme BWNextUp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`.
- Run the web suite with `pnpm exec vitest run` and `pnpm build`. Run `supabase/tests/native_schedule.sql` against a disposable test database to check member isolation, multiple roles, widget credential revocation, reminder claims, RSVP changes and daylight saving time.
- On a signed physical iPhone, verify both OAuth flows, an offline return, denied notification permission, and sign-out followed by a different member signing in. Check all three widgets at both sizes. Open a notification and a widget after the ten-minute timeout, cancel authentication, then unlock and verify the destination.
- Test one assignment, change its rehearsal, decline all roles and cancel an event. Verify only the intended devices receive each alert, including the production APNs environment on TestFlight. Check Dynamic Type, VoiceOver, Reduce Transparency and dark mode through a service cycle with a leader and members.
