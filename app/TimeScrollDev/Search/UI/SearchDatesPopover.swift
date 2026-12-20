import SwiftUI

/// From and To, for a range the quick choices don't cover.
struct SearchDatesPopover: View {
  @Binding var filters: SearchFilters
  let onDone: () -> Void

  @State private var start = Calendar.current.startOfDay(for: Date())
  @State private var end = Date()

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Grid(alignment: .leading) {
        GridRow {
          Text("From")
          DatePicker("From", selection: $start, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
        }
        GridRow {
          Text("To")
          DatePicker("To", selection: $end, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
        }
      }
      HStack {
        Spacer()
        Button("Apply") {
          (filters.start, filters.end) = (min(start, end), max(start, end))
          onDone()
        }
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(12)
    .onAppear {
      start = filters.start ?? start
      end = filters.end ?? end
    }
  }
}
