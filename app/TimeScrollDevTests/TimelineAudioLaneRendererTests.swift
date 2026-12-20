import Foundation
import Testing
@testable import TimeScroll

/// Back-to-back audio captures from one source draw as one stretch.
@MainActor
struct TimelineAudioLaneRendererTests {
  private func audio(_ id: Int64, at startMs: Int64, lasting durationMs: Int64, source: AudioSourceKind? = .microphone) -> SnapshotMeta {
    SnapshotMeta(id: id, startedAtMs: startMs, endedAtMs: nil, path: "/tmp/\(id).m4a", appBundleId: nil, appName: nil,
                 thumbPath: nil, captureKind: .audio, audioSourceKind: source, audioAssetId: id, audioDurationMs: durationMs)
  }

  private func spans(_ metas: [SnapshotMeta]) -> [TimelineAudioSpan] {
    TimelineAudioLaneRenderer.mergeSpans(from: metas, endMs: { $0.startedAtMs + ($0.audioDurationMs ?? 0) })
  }

  @Test func noAudioMakesNoSpans() {
    #expect(spans([]).isEmpty)
  }

  @Test func oneCaptureIsOneSpan() {
    let merged = spans([audio(1, at: 1_000, lasting: 30_000)])
    #expect(merged.count == 1)
    #expect(merged[0].startMs == 1_000)
    #expect(merged[0].endMs == 31_000)
    #expect(merged[0].items.map(\.id) == [1])
  }

  @Test func capturesWithinTheGapMerge() {
    let gap = TimelineAudioLaneRenderer.allowedGapMs
    let merged = spans([audio(1, at: 0, lasting: 30_000), audio(2, at: 30_000 + gap, lasting: 30_000)])
    #expect(merged.count == 1)
    #expect(merged[0].endMs == 60_000 + gap)
    #expect(merged[0].items.map(\.id) == [1, 2])
  }

  @Test func capturesPastTheGapStaySeparate() {
    let gap = TimelineAudioLaneRenderer.allowedGapMs
    let merged = spans([audio(1, at: 0, lasting: 30_000), audio(2, at: 30_001 + gap, lasting: 30_000)])
    #expect(merged.map(\.startMs) == [0, 30_001 + gap])
  }

  @Test func differentSourcesNeverMerge() {
    let merged = spans([audio(1, at: 0, lasting: 30_000, source: .microphone),
                        audio(2, at: 30_000, lasting: 30_000, source: .system),
                        audio(3, at: 60_000, lasting: 30_000, source: .system)])
    #expect(merged.map(\.sourceKind) == [.microphone, .system])
    #expect(merged[1].items.map(\.id) == [2, 3])
  }

  @Test func aShortCaptureInsideALongOneDoesNotShortenTheSpan() {
    let merged = spans([audio(1, at: 0, lasting: 60_000), audio(2, at: 10_000, lasting: 5_000)])
    #expect(merged.count == 1)
    #expect(merged[0].endMs == 60_000)
  }
}
