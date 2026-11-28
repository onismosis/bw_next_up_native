import SwiftUI

struct Availability: View {
  let store: MemberStore
  @State private var editing = false
  @State private var id: Int?
  @State private var from = Date.now
  @State private var to = Date.now
  @State private var reason = ""
  var body: some View {
    NavigationStack {
      List {
        ForEach(store.blockouts) { row in
          Button {
            id = row.id
            from = parseDay(row.start_date)
            to = parseDay(row.end_date)
            reason = row.reason
            editing = true
          } label: {
            VStack(alignment: .leading) {
              Text(row.reason)
              Text("\(row.start_date) – \(row.end_date)").font(.caption)
            }
          }.swipeActions {
            Button("Delete", role: .destructive) {
              store.perform {
                _ = try await store.client?.from("blockouts").delete().eq("id", value: row.id)
                  .select("id").single().execute()
                try await store.refresh()
              }
            }
          }
        }
        if store.blockouts.isEmpty { Text("No unavailable dates.") }
      }.navigationTitle("Availability")
        .toolbar {
          Button("Add blockout", systemImage: "plus") {
            id = nil
            from = .now
            to = from
            reason = ""
            editing = true
          }
        }
        .sheet(isPresented: $editing) {
          NavigationStack {
            Form {
              DatePicker("From", selection: $from, displayedComponents: .date)
              DatePicker(
                "Through", selection: $to, in: Calendar.current.startOfDay(for: from)...,
                displayedComponents: .date)
              TextField("Reason", text: $reason, axis: .vertical)
            }.navigationTitle("Unavailable dates")
              .onChange(of: from) { _, value in if to < value { to = value } }
              .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                ToolbarItem(placement: .confirmationAction) {
                  Button("Save") {
                    store.perform {
                      try await store.saveBlockout(
                        id: id, from: from, to: to,
                        reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
                      editing = false
                    }
                  }.disabled(
                    store.working || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      || reason.count > 500)
                }
              }
          }
        }
    }
  }
}
