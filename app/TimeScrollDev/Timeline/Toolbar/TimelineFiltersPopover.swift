import SwiftUI

/// The timeline's filters: dates, apps and media.
struct TimelineFiltersPopover: View {
    @ObservedObject var model: TimelineModel
    @Binding var startDate: Date?
    @Binding var endDate: Date?
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("From:")
                DatePicker("From", selection: Binding(get: { startDate ?? Date() }, set: { startDate = $0 }), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
            }
            HStack(spacing: 8) {
                Text("To:")
                DatePicker("To", selection: Binding(get: { endDate ?? Date() }, set: { endDate = $0 }), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Apps:")
                TimelineAppMultiFilter(selected: $model.selectedAppBundleIds)
                    .frame(minHeight: 140, maxHeight: 220)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Media:")
                HStack(spacing: 16) {
                    Toggle("Screen", isOn: Binding(
                        get: { model.selectedCaptureKinds.contains(.screen) },
                        set: { enabled in
                            if enabled { model.selectedCaptureKinds.insert(.screen) }
                            else { model.selectedCaptureKinds.remove(.screen) }
                        }
                    ))
                    .toggleStyle(.checkbox)

                    Toggle("Audio", isOn: Binding(
                        get: { model.selectedCaptureKinds.contains(.audio) },
                        set: { enabled in
                            if enabled { model.selectedCaptureKinds.insert(.audio) }
                            else {
                                model.selectedCaptureKinds.remove(.audio)
                                model.selectedAudioSourceKinds.removeAll()
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }

                if model.selectedCaptureKinds.contains(.audio) || !model.selectedAudioSourceKinds.isEmpty {
                    HStack(spacing: 16) {
                        Toggle("Microphone", isOn: Binding(
                            get: { model.selectedAudioSourceKinds.contains(.microphone) },
                            set: { enabled in
                                if enabled { model.selectedAudioSourceKinds.insert(.microphone) }
                                else { model.selectedAudioSourceKinds.remove(.microphone) }
                            }
                        ))
                        .toggleStyle(.checkbox)

                        Toggle("System Audio", isOn: Binding(
                            get: { model.selectedAudioSourceKinds.contains(.system) },
                            set: { enabled in
                                if enabled { model.selectedAudioSourceKinds.insert(.system) }
                                else { model.selectedAudioSourceKinds.remove(.system) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                    .padding(.leading, 14)
                }
            }
            if model.knownDisplays.count > 1 {
                let labels = DisplayInfo.labels(for: model.knownDisplays)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Displays:")
                    ForEach(model.knownDisplays) { display in
                        Toggle(labels[display.key] ?? display.name, isOn: Binding(
                            get: { model.selectedDisplayKeys.contains(display.key) },
                            set: { enabled in
                                if enabled { model.selectedDisplayKeys.insert(display.key) }
                                else { model.selectedDisplayKeys.remove(display.key) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Divider()
            HStack {
                Button("Clear Dates") {
                    startDate = nil
                    endDate = nil
                }
                Button("Clear Apps") {
                    model.selectedAppBundleIds.removeAll()
                }
                Button("Clear Media") {
                    model.selectedCaptureKinds.removeAll()
                    model.selectedAudioSourceKinds.removeAll()
                }
                if model.knownDisplays.count > 1 {
                    Button("Clear Displays") {
                        model.selectedDisplayKeys.removeAll()
                    }
                }
                Spacer()
                Button("Done") { onDone() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
