import SwiftUI

/// The Warp point window's content: a name, what was saved, and Save and Discard; or, when no
/// point could be added, why.
struct TimeWarpPointNoteView: View {
  static let width: CGFloat = 400

  @ObservedObject var model: TimeWarpPointNoteModel
  @FocusState private var isFocused: Bool

  var body: some View {
    Group {
      if let problem = model.problem {
        self.problem(problem)
      } else {
        naming
      }
    }
    .padding(16)
    .frame(width: Self.width)
    .onChange(of: model.focusRequest) { _, _ in isFocused = true }
    .onAppear { isFocused = true }
  }

  private var naming: some View {
    VStack(alignment: .leading, spacing: 14) {
      TextField("Name (optional)", text: $model.text)
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .focused($isFocused)
        .onSubmit { model.onSave(model.text) }
        .onExitCommand { model.onCancel() }
      HStack(spacing: 8) {
        saved
        Spacer(minLength: 12)
        Button("Discard") { model.onCancel() }
          .keyboardShortcut(.cancelAction)
        Button("Save") { model.onSave(model.text) }
          .keyboardShortcut(.defaultAction)
      }
    }
  }

  private func problem(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Label(text, systemImage: "exclamationmark.triangle")
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("OK") { model.onCancel() }
          .keyboardShortcut(.defaultAction)
      }
    }
  }

  /// What the point holds, once the windows have been read.
  @ViewBuilder private var saved: some View {
    if let summary = model.summary {
      Text(summary)
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
    } else {
      ProgressView()
        .controlSize(.small)
    }
  }
}
