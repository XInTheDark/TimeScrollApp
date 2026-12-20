import Combine

/// What the Warp point window shows, and what Save and Discard do.
@MainActor
final class TimeWarpPointNoteModel: ObservableObject {
  @Published var text = ""
  /// What was saved, once the windows have been read.
  @Published var summary: String?
  /// Why no point was added; shown in place of the name field.
  @Published var problem: String?
  @Published var focusRequest = 0
  var onSave: (String) -> Void = { _ in }
  var onCancel: () -> Void = {}
}
