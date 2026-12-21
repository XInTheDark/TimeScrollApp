import SwiftUI

/// The selected Warp point: its name, screen and windows, and the two ways back.
struct TimeWarpPointDetailView: View {
  @ObservedObject var model: TimeWarpPointsModel
  let point: TimeWarpSavedPoint
  @State private var name = ""
  @State private var isRestoring = false
  @State private var isDeleting = false
  @FocusState private var isNaming: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let snapshot = model.snapshot {
            TimeWarpPointThumbnail(snapshot: snapshot, maxPixel: 720)
              .frame(maxWidth: 260, maxHeight: 165)
          }
          windows
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      footer
    }
    .onAppear { name = point.name }
    .onChange(of: point.id) { _, _ in name = point.name }
    .onChange(of: isNaming) { _, focused in if !focused { model.rename(point, to: name) } }
    .sheet(isPresented: $isRestoring) {
      // On the displays connected now, which is where the windows will go.
      TimeWarpRestoreSheet(layout: TimeWarpRestoreLayout(windows: model.restoreWindows, displays: TimeWarpDisplay.current(),
                                                         usable: TimeWarpUsableFrames.current()),
                           onCancel: { isRestoring = false },
                           onRestore: {
                             isRestoring = false
                             Task { await model.restore() }
                           })
    }
    .confirmationDialog("Delete this Warp point?", isPresented: $isDeleting) {
      Button("Delete", role: .destructive) { model.delete(point) }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        TextField("Name", text: $name, prompt: Text("Name this Warp point"))
          .textFieldStyle(.plain)
          .font(.title3.weight(.semibold))
          .focused($isNaming)
          .onSubmit { model.rename(point, to: name) }
        Text(TimeWarpPointText.dateTime(point.timeMs))
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      if let snapshot = model.snapshot {
        Button("Show in Timeline") { TimelineJumpRequest.shared.show(snapshot) }
          .fixedSize()
      }
      Button {
        isDeleting = true
      } label: {
        Image(systemName: "trash")
      }
      .help("Delete Warp point")
      .accessibilityLabel("Delete Warp point")
    }
    .padding(16)
  }

  @ViewBuilder
  private var windows: some View {
    if let workspace = model.workspace, !workspace.windows.isEmpty {
      TimeWarpPointWindowList(workspace: workspace, selection: $model.selection)
    } else if model.isLoadingDetail {
      ProgressView()
        .frame(maxWidth: .infinity)
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Text("No windows were saved with this point.")
          .foregroundStyle(.secondary)
        Button("Time Warp to This Moment") { TimeWarpWindowController.shared.present(momentMs: point.timeMs) }
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if model.isWorking {
        ProgressView()
          .controlSize(.small)
      } else if let status = model.status {
        Text(status)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 8)
      Button("Restore Windows…") { isRestoring = true }
        .disabled(model.restoreWindows.isEmpty || model.isWorking)
        .fixedSize()
      Button(openTitle) { Task { await model.open() } }
        .keyboardShortcut(.defaultAction)
        .disabled(model.openItems.isEmpty || model.isWorking)
        .fixedSize()
    }
    .padding(16)
  }

  private var openTitle: String {
    let count = model.openItems.count
    return count == 0 ? "Open" : "Open \(count) \(count == 1 ? "Item" : "Items")"
  }
}
