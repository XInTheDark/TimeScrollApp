import Foundation
import Testing
@testable import TimeScroll

struct TestHostIsolationTests {
  @Test func unitTestHostNeverUsesLiveSharedSupportRoot() {
    #expect(TestHostEnvironment.isRunningUnitTests)
    #expect(!StoragePaths.canUseManagedAppGroupAccess())
    let supportRoot = StoragePaths.sharedSupportRoot().standardizedFileURL.path
    let liveSupportRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("TimeScrollShared", isDirectory: true).standardizedFileURL.path
    #expect(supportRoot != liveSupportRoot)
    #expect(supportRoot == TestHostEnvironment.isolatedSharedSupportRoot.standardizedFileURL.path)
  }
}
