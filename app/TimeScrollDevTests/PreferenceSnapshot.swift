import Foundation

/// Saves preference values before a test changes them. Tests run hosted in the app and share its
/// `UserDefaults`, so a value left behind replaces the user's own setting.
struct PreferenceSnapshot {
  private let defaults: UserDefaults
  private let values: [String: Any?]

  init(keys: [String], defaults: UserDefaults = .standard) {
    self.defaults = defaults
    values = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
  }

  /// Puts every saved key back as it was, removing keys that did not exist.
  func restore() {
    for (key, value) in values {
      if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
  }
}
