import SwiftUI

/// Time, App and Type, as menus that say what they are set to.
struct SearchFilterMenus: View {
  @Binding var filters: SearchFilters
  let appCounts: [SearchAppCount]
  let showsMedia: Bool

  @State private var picksDates = false

  var body: some View {
    HStack(spacing: 6) {
      timeMenu
        .popover(isPresented: $picksDates, arrowEdge: .bottom) {
          SearchDatesPopover(filters: $filters) { picksDates = false }
        }
      appMenu
      if showsMedia { mediaMenu }
    }
    .menuStyle(.button)
    .fixedSize()
  }

  private var timeMenu: some View {
    let current = SearchTimePreset.matching(start: filters.start, end: filters.end)
    return Menu(current?.title ?? "Custom dates") {
      ForEach(SearchTimePreset.allCases, id: \.self) { preset in
        Toggle(preset.title, isOn: Binding(get: { preset == current }, set: { _ in
          (filters.start, filters.end) = preset.dates()
        }))
      }
      Divider()
      Button("Custom…") { picksDates = true }
    }
    .tint(current == .any ? nil : Color.accentColor)
  }

  private var appMenu: some View {
    Menu(appTitle) {
      Toggle("Any app", isOn: Binding(get: { filters.appBundleIds.isEmpty }, set: { _ in filters.appBundleIds = [] }))
      Divider()
      ForEach(apps, id: \.bundleId) { app in
        Toggle(app.count > 0 ? "\(app.name) (\(app.count))" : app.name, isOn: Binding(
          get: { filters.appBundleIds.contains(app.bundleId) },
          set: { chosen in
            if chosen { filters.appBundleIds.insert(app.bundleId) } else { filters.appBundleIds.remove(app.bundleId) }
          }))
      }
    }
    .tint(filters.appBundleIds.isEmpty ? nil : Color.accentColor)
  }

  /// Apps with results, plus any chosen one that has none.
  private var apps: [SearchAppCount] {
    let listed = Set(appCounts.map(\.bundleId))
    let others = filters.appBundleIds.subtracting(listed).sorted().map {
      SearchAppCount(bundleId: $0, name: TimeWarpIcons.appName($0) ?? $0, count: 0)
    }
    return appCounts + others
  }

  private var appTitle: String {
    switch filters.appBundleIds.count {
    case 0: return "Any app"
    case 1: return apps.first { filters.appBundleIds.contains($0.bundleId) }?.name ?? "1 app"
    default: return "\(filters.appBundleIds.count) apps"
    }
  }

  private var mediaMenu: some View {
    let current = filters.media
    return Menu(current?.title ?? "Custom types") {
      ForEach(SearchFilters.Media.allCases, id: \.self) { media in
        Toggle(media.title, isOn: Binding(get: { media == current }, set: { _ in filters.apply(media) }))
      }
    }
    .tint(current == .all ? nil : Color.accentColor)
  }
}
