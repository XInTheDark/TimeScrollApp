import Foundation

/// Everything that decides what a search finds and in which order.
struct SearchCriteria: Equatable, Sendable {
  enum Sort: String, CaseIterable, Sendable {
    case best, newest, oldest

    var title: String {
      switch self {
      case .best: return "Best match"
      case .newest: return "Newest"
      case .oldest: return "Oldest"
      }
    }
  }

  var text = ""
  var usesAI = false
  var sort = Sort.best
  var appBundleIds: [String]?
  var captureKinds: [CaptureKind]?
  var audioSourceKinds: [AudioSourceKind]?
  /// The displays to keep to, when the history has several.
  var displayKeys: [String]?
  var startMs: Int64?
  var endMs: Int64?
  var fuzziness = SettingsStore.Fuzziness.low
  var intelligentAccuracy = true

  var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Quotes ask for that exact text, so they are a text search even with AI on.
  var ranksByMeaning: Bool { usesAI && !trimmed.isEmpty && !trimmed.contains("\"") }

  /// With nothing typed this is the latest screens, which only have one sensible order.
  var effectiveSort: Sort { trimmed.isEmpty ? .newest : sort }

  var isFiltered: Bool {
    appBundleIds != nil || captureKinds != nil || audioSourceKinds != nil || displayKeys != nil
      || startMs != nil || endMs != nil
  }

  /// Pages, files and windows come from screen activity, not audio.
  var includesScreen: Bool {
    audioSourceKinds == nil && (captureKinds?.contains(.screen) ?? true)
  }

  var withoutFilters: SearchCriteria {
    var copy = self
    copy.appBundleIds = nil
    copy.captureKinds = nil
    copy.audioSourceKinds = nil
    copy.displayKeys = nil
    copy.startMs = nil
    copy.endMs = nil
    return copy
  }

  var matcher: SearchTermMatcher {
    SearchTermMatcher(trimmed, fuzziness: fuzziness, intelligentAccuracy: intelligentAccuracy)
  }
}
