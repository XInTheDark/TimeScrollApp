import SwiftUI

/// Zoom out, a logarithmic zoom slider, and zoom in.
struct TimelineZoomControls: View {
    @ObservedObject var model: TimelineModel

    private let minMsPerPt = TimelineModel.minMsPerPoint
    private let maxMsPerPt = TimelineModel.maxMsPerPoint
    private let zoomStep: Double = 1.25

    var body: some View {
        Button(action: { model.msPerPoint = min(maxMsPerPt, model.msPerPoint * zoomStep) }) {
            Image(systemName: "minus")
        }
        .buttonStyle(.bordered)
        .help("Zoom out")
        .accessibilityLabel("Zoom out")

        Slider(value: Binding(get: {
            let clamped = min(max(model.msPerPoint, minMsPerPt), maxMsPerPt)
            let logMin = log(minMsPerPt)
            let logMax = log(maxMsPerPt)
            let logVal = log(clamped)
            return (logMax - logVal) / (logMax - logMin)
        }, set: { value in
            let logMin = log(minMsPerPt)
            let logMax = log(maxMsPerPt)
            let logVal = logMax - value * (logMax - logMin)
            let msPerPoint = exp(logVal)
            model.msPerPoint = min(max(msPerPoint, minMsPerPt), maxMsPerPt)
        }))
        .frame(width: 140)

        Button(action: { model.msPerPoint = max(minMsPerPt, model.msPerPoint / zoomStep) }) {
            Image(systemName: "plus")
        }
        .buttonStyle(.bordered)
        .help("Zoom in")
        .accessibilityLabel("Zoom in")
    }
}
