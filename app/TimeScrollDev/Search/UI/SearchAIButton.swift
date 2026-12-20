import SwiftUI

/// At the end of the search field: lit, search ranks by meaning; off, it finds the words.
struct SearchAIButton: View {
  let isOn: Bool
  let isAvailable: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      Label("AI", systemImage: "sparkle")
        .labelStyle(.titleAndIcon)
        .font(.callout.weight(.semibold))
    }
    .buttonStyle(.bordered)
    .tint(isOn && isAvailable ? Color.accentColor : nil)
    .disabled(!isAvailable)
    .help(isAvailable ? "Search by meaning" : "Enable AI search in Settings first")
    .accessibilityLabel("AI search")
    .accessibilityAddTraits(isOn && isAvailable ? [.isSelected] : [])
  }
}
