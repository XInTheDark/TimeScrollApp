import Foundation
import XCTest
@testable import TimeScroll

/// The loader against a real database in a throwaway folder.
final class SearchLoaderIntegrationTests: XCTestCase {
  private var root: URL!
  private var storageRoot: StorageRootSnapshot!

  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    storageRoot = StorageRootSnapshot()
    DB.shared.close()
    let root = root!
    await MainActor.run { StoragePaths.setStorageFolder(root) }
    try DB.shared.openIfNeeded()
  }

  override func tearDown() async throws {
    storageRoot.restore()
    try? FileManager.default.removeItem(at: root)
  }

  @discardableResult
  private func insert(at time: Int64, text: String, app: String = "com.a") throws -> Int64 {
    let id = try DB.shared.insertSnapshot(startedAtMs: time, path: "/media/\(time).heic", text: "", appBundleId: app,
                                          appName: app, boxes: [], bytes: 1, format: "heic")
    try DB.shared.updateFTS(rowId: id, content: text)
    return id
  }

  private func rows(_ criteria: SearchCriteria) async -> [SearchRow] {
    await SearchResultsLoader.live(criteria).nextChunk().rows
  }

  func testTextSearchGroupsOrdersAndFilters() async throws {
    let old = try insert(at: 1_000_000, text: "Quarterly zebra report\nsales by region")
    let newer = try insert(at: 2_000_000, text: "Quarterly zebra report\nsales by region")
    let other = try insert(at: 3_000_000, text: "region of sales, zebra crossing", app: "com.b")

    let best = await rows(SearchCriteria(text: "zebra"))
    XCTAssertEqual(best.map { $0.screens.map(\.id) }, [[other], [newer, old]])

    let phrase = await rows(SearchCriteria(text: "sales by region"))
    XCTAssertEqual(phrase.first?.screens.map(\.id), [newer, old])
    XCTAssertEqual(phrase.first?.tier, 1)

    let oldest = await rows(SearchCriteria(text: "zebra", sort: .oldest))
    XCTAssertEqual(oldest.first?.screens.last?.id, old)

    let filtered = await rows(SearchCriteria(text: "zebra", appBundleIds: ["com.b"]))
    XCTAssertEqual(filtered.map { $0.screens.map(\.id) }, [[other]])

    let latest = await rows(SearchCriteria())
    XCTAssertEqual(latest.first?.screens.first?.id, other)

    let nothing = await rows(SearchCriteria(text: "giraffe"))
    XCTAssertTrue(nothing.isEmpty)
  }
}
