import SwiftUI

/// The saved windows, front first, each with its tabs or file, all checkable.
struct TimeWarpPointWindowList: View {
  let workspace: TimeWarpWorkspace
  @Binding var selection: TimeWarpWorkspaceSelection

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 6) {
      ForEach(workspace.windows) { window in
        Section {
          // Ids must be unique across all windows, or the lazy stack drops rows.
          ForEach(window.items.isEmpty ? [] : TimeWarpWorkspaceSelection.keys(window), id: \.self) { key in
            itemRow(window.items[key.item], key: key)
              .padding(.leading, 46)
          }
        } header: {
          windowHeader(window)
            .padding(.top, window.id == workspace.windows.first?.id ? 0 : 8)
        }
      }
    }
  }

  private func windowHeader(_ window: TimeWarpWorkspace.Window) -> some View {
    let app = window.appName ?? window.appBundleId
    return Toggle(sources: TimeWarpWorkspaceSelection.keys(window).map(binding), isOn: \.self) {
      HStack(spacing: 8) {
        AppBundleIconView(bundleId: window.appBundleId, size: 18, cornerRadius: 4)
        Text(app)
          .font(.headline)
          .fixedSize()
        if let title = window.title, title != app {
          Text(title)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
    }
    .toggleStyle(.checkbox)
  }

  private func itemRow(_ item: TimeWarpWorkspace.Item, key: TimeWarpWorkspaceSelection.Key) -> some View {
    let text = TimeWarpItemText(item: TimeWarpPlanItem(item, appBundleId: ""))
    return Toggle(isOn: binding(key)) {
      HStack(spacing: 8) {
        Text(text.title)
          .lineLimit(1)
          .truncationMode(.tail)
        // Where it is, briefly; the whole address or path is in the tooltip.
        if let place = Self.place(item), place != text.title {
          Text(place)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
        }
      }
    }
    .toggleStyle(.checkbox)
    .help(item.value)
  }

  /// A page's site, or a file's folder name.
  static func place(_ item: TimeWarpWorkspace.Item) -> String? {
    switch item.kind {
    case .page:
      guard let host = URLComponents(string: item.value)?.host else { return nil }
      return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    case .document, .folder:
      let parent = (item.value as NSString).deletingLastPathComponent
      return (parent as NSString).lastPathComponent
    default:
      return nil
    }
  }

  private func binding(_ key: TimeWarpWorkspaceSelection.Key) -> Binding<Bool> {
    Binding(get: { selection.isChecked(key) }, set: { selection.set(key, checked: $0) })
  }
}
