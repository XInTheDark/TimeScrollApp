import Foundation

/// Detects when the app binary is launched as an XCTest/Swift Testing host so unit tests never
/// touch the user's live storage root, shared settings, database, MCP socket, or capture streams.
enum TestHostEnvironment {
  static let isRunningUnitTests: Bool = {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || NSClassFromString("XCTestCase") != nil
  }()

  /// Per-process scratch root used in place of `~/Library/Application Support/TimeScrollShared`
  /// whenever `isRunningUnitTests` is true.
  static let isolatedSharedSupportRoot: URL = {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("TimeScrollTestHost-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
  }()
}
