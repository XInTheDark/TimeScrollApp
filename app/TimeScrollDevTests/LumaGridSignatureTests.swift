import CoreVideo
import Foundation
import Testing
@testable import TimeScroll

struct LumaGridSignatureTests {
  private func makeNV12Buffer(width: Int, height: Int, fill: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      width,
      height,
      kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      nil,
      &pixelBuffer
    )
    #expect(status == kCVReturnSuccess)
    let pb = try #require(pixelBuffer)
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 0)).assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    for y in 0..<height {
      let row = base + y * stride
      for x in 0..<width {
        row[x] = fill(x, y)
      }
    }
    return pb
  }

  /// Reference implementation matching the original per-pixel division loop.
  private func referenceCells(pixelBuffer: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
    let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let pixels = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let columns = LumaGridSignature.columns
    let rows = LumaGridSignature.rows
    var sums = [UInt32](repeating: 0, count: columns * rows)
    var counts = [UInt32](repeating: 0, count: columns * rows)
    var y = 0
    while y < height {
      let cellRow = (y * rows / height) * columns
      let row = pixels + y * stride
      var x = 0
      while x < width {
        let cell = cellRow + x * columns / width
        sums[cell] &+= UInt32(row[x])
        counts[cell] &+= 1
        x += 2
      }
      y += 2
    }
    return zip(sums, counts).map { sum, count in count > 0 ? UInt8(sum / count) : 0 }
  }

  @Test func matchesReferenceBitForBitAcrossResolutions() throws {
    let sizes: [(Int, Int)] = [
      (64, 36),
      (65, 37),
      (127, 71),
      (128, 72),
      (319, 199),
      (640, 480),
      (1280, 720),
      (1920, 1080),
      (2419, 1571),
      (2560, 1440),
    ]
    for (width, height) in sizes {
      let pb = try makeNV12Buffer(width: width, height: height) { x, y in
        UInt8((x &* 31 &+ y &* 17 &+ ((x ^ y) & 0x3F)) & 0xFF)
      }
      let sig = try #require(LumaGridSignature(pixelBuffer: pb))
      let expected = referenceCells(pixelBuffer: pb)
      #expect(sig.cells == expected, "Mismatch at \(width)x\(height)")
    }
  }

  @Test func rejectsSmallAndNonNV12Buffers() throws {
    let small = try makeNV12Buffer(width: 63, height: 36) { _, _ in 128 }
    #expect(LumaGridSignature(pixelBuffer: small) == nil)

    var bgra: CVPixelBuffer?
    #expect(CVPixelBufferCreate(kCFAllocatorDefault, 128, 72, kCVPixelFormatType_32BGRA, nil, &bgra) == kCVReturnSuccess)
    #expect(LumaGridSignature(pixelBuffer: try #require(bgra)) == nil)
  }

  @Test func uniformExtremesNeverOverflow() throws {
    let white = try makeNV12Buffer(width: 1920, height: 1080) { _, _ in 255 }
    let black = try makeNV12Buffer(width: 1920, height: 1080) { _, _ in 0 }
    let whiteSig = try #require(LumaGridSignature(pixelBuffer: white))
    let blackSig = try #require(LumaGridSignature(pixelBuffer: black))
    #expect(whiteSig.cells.allSatisfy { $0 == 255 })
    #expect(blackSig.cells.allSatisfy { $0 == 0 })
    #expect(whiteSig.changedCells(comparedTo: blackSig) == LumaGridSignature.columns * LumaGridSignature.rows)
  }
}
