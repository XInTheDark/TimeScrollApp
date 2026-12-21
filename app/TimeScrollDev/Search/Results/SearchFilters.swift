import Foundation

/// The filters shared by the toolbar's popover, the search header and the timeline.
struct SearchFilters: Equatable {
  var start: Date?
  var end: Date?
  var appBundleIds: Set<String> = []
  var captureKinds: Set<CaptureKind> = []
  var audioSourceKinds: Set<AudioSourceKind> = []
  var displayKeys: Set<String> = []

  /// The Type filter's choices.
  enum Media: CaseIterable {
    case all, screen, audio, microphone, system

    var title: String {
      switch self {
      case .all: return "Screen & audio"
      case .screen: return "Screen"
      case .audio: return "Audio"
      case .microphone: return "Microphone"
      case .system: return "System Audio"
      }
    }
  }

  /// Nil for a combination only the popover can make.
  var media: Media? {
    Media.allCases.first { media in
      var copy = self
      copy.apply(media)
      return copy == self
    }
  }

  mutating func apply(_ media: Media) {
    switch media {
    case .all: (captureKinds, audioSourceKinds) = ([], [])
    case .screen: (captureKinds, audioSourceKinds) = ([.screen], [])
    case .audio: (captureKinds, audioSourceKinds) = ([.audio], [])
    case .microphone: (captureKinds, audioSourceKinds) = ([.audio], [.microphone])
    case .system: (captureKinds, audioSourceKinds) = ([.audio], [.system])
    }
  }
}
