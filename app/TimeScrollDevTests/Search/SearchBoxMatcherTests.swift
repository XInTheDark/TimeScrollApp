import CoreGraphics
import Testing
@testable import TimeScroll

struct SearchBoxMatcherTests {
  private func box(_ text: String, x: CGFloat = 0.1, y: CGFloat) -> DB.OCRBoxRow {
    DB.OCRBoxRow(text: text, rect: CGRect(x: x, y: y, width: 0.3, height: 0.02))
  }

  @Test func everyMatchingBoxOnce() {
    let boxes = [box("Lisbon", y: 0.5), box("Lisbon", y: 0.5), box("Porto", y: 0.4), box("to Lisbon", y: 0.3)]
    #expect(SearchBoxMatcher.matches(in: boxes, matcher: SearchFixtures.matcher("lisbon")).count == 2)
    #expect(SearchBoxMatcher.matches(in: boxes, matcher: SearchFixtures.matcher("")).isEmpty)
  }

  @Test func theBodyWinsOverMenuAndAddressBars() {
    let boxes = [box("Lisbon menu", y: 0.98), box("skylane.example/lisbon", y: 0.9), box("Copenhagen to Lisbon", y: 0.6)]
    let chrome = SearchChrome(address: "https://skylane.example/lisbon", title: "Copenhagen to Lisbon – Skylane")
    let best = SearchBoxMatcher.best(in: boxes, matcher: SearchFixtures.matcher("lisbon"), chrome: chrome)
    // The heading repeats the title, but it is in the page.
    #expect(best?.minY == 0.6)
    let tabs = [box("Copenhagen to Lisbon", y: 0.92), box("Book Lisbon now", y: 0.3)]
    #expect(SearchBoxMatcher.best(in: tabs, matcher: SearchFixtures.matcher("lisbon"), chrome: chrome)?.minY == 0.3)
    let more = [box("sales", y: 0.8), box("sales by region", y: 0.2)]
    #expect(SearchBoxMatcher.best(in: more, matcher: SearchFixtures.matcher("sales region"))?.minY == 0.2)
    #expect(SearchBoxMatcher.best(in: [box("Porto", y: 0.5)], matcher: SearchFixtures.matcher("lisbon")) == nil)
  }

  @Test func cropsStayInsideTheScreenAndStartLinesAtTheirBeginning() {
    let image = CGSize(width: 960, height: 600)
    let line = CGRect(x: 0.25, y: 0.5, width: 0.2, height: 0.02)
    let crop = SearchCrop.rect(around: line, image: image, aspect: 1.6)
    #expect(crop.minX <= 0.25 * 960)
    #expect(crop.minX > 0.2 * 960)
    #expect(crop.maxX >= 0.45 * 960)
    #expect(abs(crop.width / crop.height - 1.6) < 0.02)
    for corner in [CGRect(x: 0, y: 0, width: 0.1, height: 0.02), CGRect(x: 0.95, y: 0.98, width: 0.05, height: 0.02)] {
      let crop = SearchCrop.rect(around: corner, image: image, aspect: 1.6)
      #expect(CGRect(origin: .zero, size: image).contains(crop))
    }
    #expect(SearchCrop.rect(around: line, image: .zero, aspect: 1.6) == .zero)
  }

  @Test func aLineWiderThanTheCropIsShownFromItsStart() {
    let line = CGRect(x: 0.2, y: 0.5, width: 0.7, height: 0.02)
    let crop = SearchCrop.rect(around: line, image: CGSize(width: 1000, height: 600), aspect: 1.6)
    #expect(crop.minX < 200)
    #expect(crop.minX > 150)
  }

  @Test func zoomKeepsTheMatchInView() {
    let size = CGSize(width: 2000, height: 1200)
    let match = CGRect(x: 0.9, y: 0.95, width: 0.08, height: 0.02)
    let zoom = ZoomScrollView.zoomRect(match, in: size)
    #expect(CGRect(origin: .zero, size: size).contains(zoom))
    #expect(zoom.contains(CGPoint(x: match.midX * size.width, y: match.midY * size.height)))
    #expect(zoom.width < size.width / 2)
  }
}
