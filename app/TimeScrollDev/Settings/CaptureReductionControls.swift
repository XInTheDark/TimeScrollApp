import SwiftUI

/// Settings that make TimeScroll take fewer captures: skipping screens that barely changed and
/// slowing down while nothing happens.
struct CaptureReductionControls: View {
  @ObservedObject var settings: SettingsStore
  @State private var showDetails = false

  var body: some View {
    Toggle("Skip near-duplicates", isOn: $settings.dedupEnabled)
    Toggle("Adaptive sampling", isOn: $settings.adaptiveSampling)
      .help("Captures less often while the screen stays the same.")

    DisclosureGroup("Details", isExpanded: $showDetails) {
      VStack(alignment: .leading, spacing: 12) {
        LabeledContent("Duplicate tolerance") {
          SettingsSlider(
            value: Binding(get: { Double(settings.dedupHammingThreshold) }, set: { settings.dedupHammingThreshold = Int($0) }),
            in: 0...16,
            step: 1,
            valueText: "\(settings.dedupHammingThreshold)"
          )
          .disabled(!settings.dedupEnabled)
        }

        LabeledContent("Longest interval") {
          SettingsSlider(
            value: $settings.adaptiveMaxInterval,
            in: 5.0...30.0,
            step: 5.0,
            valueText: String(format: "%.0f s", settings.adaptiveMaxInterval)
          )
          .disabled(!settings.adaptiveSampling)
        }
      }
      .padding(.top, 8)
    }
  }
}
