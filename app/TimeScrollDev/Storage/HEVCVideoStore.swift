import Foundation
import AVFoundation
import VideoToolbox
import CoreImage
import CoreVideo
#if canImport(Collections)
import Collections
#endif
import CoreGraphics

final class HEVCVideoStore {
    static let shared = HEVCVideoStore(namespace: "default")

    /// Encrypts a finished segment's video into a TSE envelope.
    typealias Sealer = (_ video: Data, _ startMs: Int64, _ width: Int, _ height: Int) throws -> Data

    private let videosDir: () -> URL
    private let seal: Sealer
    private let onSegmentClosed: (_ stem: String, _ startMs: Int64, _ endMs: Int64) -> Void
    private let naming: HEVCSegmentNaming

    init(namespace: String,
         videosDir: @escaping () -> URL = StoragePaths.videosDir,
         seal: @escaping Sealer = HEVCVideoStore.sealWithVaultKey,
         onSegmentClosed: ((_ startMs: Int64, _ endMs: Int64) -> Void)? = nil) {
        self.videosDir = videosDir
        self.seal = seal
        if let onSegmentClosed {
            self.onSegmentClosed = { _, startMs, endMs in onSegmentClosed(startMs, endMs) }
        } else {
            self.onSegmentClosed = { stem, startMs, endMs in
                PosterManager.cleanupSegment(startMs: startMs, endMs: endMs, segmentStem: stem)
            }
        }
        self.naming = HEVCSegmentNaming(segmentMs: Self.segmentDurationMs) { start in
            let base = "seg-\(HEVCVideoStore.segmentName(start))"
            return namespace == "default" ? base : "\(base)-d\(namespace)"
        }
    }

    static func sealWithVaultKey(video: Data, startMs: Int64, width: Int, height: Int) throws -> Data {
        try FileCrypter.shared.makeTSEBlob(data: video, timestampMs: startMs, width: width, height: height,
                                           mime: encryptedSegmentMime)
    }

    /// Encrypted segments hold fragmented MP4 encoded in memory.
    static let encryptedSegmentMime = "video/mp4"
    /// Encrypted segments that could not be written yet (sealing or disk failure). Retried on the
    /// next close; bounded so a persistent failure cannot grow memory without limit.
    private static let maxUnsavedSegments = 4

    // Config
    private static let segmentDurationMs: Int64 = 60_000
    private var segmentMs: Int64 { Self.segmentDurationMs }
    /// Constant-quality target. Captures arrive seconds apart, so an average-bitrate target
    /// handed each frame a large budget; quality mode measured ~4x smaller at equal PSNR.
    private static let quality: Double = 0.8
    /// Fallback for encoders without quality-based rate control.
    private static let fallbackBitrate: Int = 300_000
    /// One keyframe per 60 s segment: frames arrive every 5-10 s, so a 10 s keyframe
    /// interval made roughly every other frame a full I-frame.
    private static let maxKeyFrameInterval: Int = 240

    // State
    private let queue = DispatchQueue(label: "TimeScroll.HEVCVideoStore")
    private let ciContext = CIContext(options: nil)
    private var current: Active?
    #if canImport(Collections)
    private var pendingFrames = Deque<QueuedFrame>()
    #else
    private var pendingFrames = FrameDeque()
    #endif
    private var draining: Bool = false
    private var awaitingCallback: Bool = false
    private var unsavedSegments: [UnsavedSegment] = []

    private struct UnsavedSegment {
        let stem: String
        let startMs: Int64
        let width: Int
        let height: Int
        let video: Data
    }

    private struct Active {
        let stem: String
        let startMs: Int64
        let encrypt: Bool
        let width: Int
        let height: Int
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        var started: Bool
        /// The live .mov when the vault is off; nil when the segment is encoded in memory.
        let outURL: URL?
        let memory: HEVCSegmentMemoryOutput?
        /// In-memory (fragmented MP4) output starts its timeline at the first frame, unlike a
        /// .mov's edit list. Repeating the first frame at time zero keeps offsets from the
        /// segment start exact for readers.
        var needsZeroAnchor: Bool
    }

    private struct QueuedFrame { let pb: CVPixelBuffer; let pts: CMTime }

    // Simple deque optimized for O(1) pops without repeated copying
    private struct FrameDeque {
        private var buf: [QueuedFrame?] = []
        private var head: Int = 0
        var isEmpty: Bool { head >= buf.count }
        mutating func append(_ f: QueuedFrame) { buf.append(f) }
        mutating func popFirst() -> QueuedFrame? {
            guard head < buf.count else { return nil }
            let v = buf[head]
            buf[head] = nil
            head &+= 1
            // Occasionally compact to keep memory bounded
            if head > 64 && head * 2 >= buf.count {
                buf.removeFirst(head)
                head = 0
            }
            return v
        }
        mutating func removeAll() { buf.removeAll(keepingCapacity: true); head = 0 }
    }

    // Public API
    /// Queues the frame for encoding and returns the file its segment is written to (the sealed
    /// .tse when `encrypt`, else the live .mov).
    @discardableResult
    func append(pixelBuffer: CVPixelBuffer, timestampMs: Int64, encrypt: Bool) -> URL {
        let key = HEVCSegmentNaming.Key(startMs: alignedStart(timestampMs), encrypt: encrypt,
                                        width: CVPixelBufferGetWidth(pixelBuffer),
                                        height: CVPixelBufferGetHeight(pixelBuffer))
        let stem = naming.stem(for: key, timestampMs: timestampMs)
        queue.async {
            autoreleasepool { try? self._append(pixelBuffer: pixelBuffer, ts: timestampMs, key: key, stem: stem) }
        }
        return url(forStem: stem, encrypt: encrypt)
    }

    /// Closes (and, with the vault on, seals) the open segment once its minute has passed,
    /// without encoding a frame. Same cutoff as `_append`.
    func closeIfExpired(nowMs: Int64) {
        guard let stem = naming.closeIfExpired(nowMs: nowMs) else { return }
        queue.async {
            guard self.current?.stem == stem else { return }
            try? self.closeCurrent()
        }
    }

    func shutdown(timeout: TimeInterval = 2.0) {
        naming.closeAll()
        let sema = DispatchSemaphore(value: 0)
        queue.async { try? self.closeCurrent(); self.saveUnsavedSegments(); sema.signal() }
        _ = sema.wait(timeout: .now() + timeout)
    }

    // Core
    private func _append(pixelBuffer: CVPixelBuffer, ts: Int64, key: HEVCSegmentNaming.Key, stem: String) throws {
        let w = key.width
        let h = key.height
        if current?.stem != stem {
            try closeCurrent()
            current = try open(stem: stem, startMs: key.startMs, width: w, height: h, encrypt: key.encrypt)
        }
        guard var c = current else { return }
        if !c.started { _ = c.writer.startWriting(); c.writer.startSession(atSourceTime: .zero); c.started = true }
        let want = c.adaptor.sourcePixelBufferAttributes?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType ?? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let pts = CMTime(value: CMTimeValue(max(0, ts - c.startMs)), timescale: 1000)
        if fmt == want {
            anchorAtZeroIfNeeded(&c, frame: pixelBuffer, pts: pts)
            enqueueFrame(pixelBuffer, pts: pts)
        } else {
            var out: CVPixelBuffer?
            guard let pool = c.adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let pb = out else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pb),
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                let ci = CIImage(cvPixelBuffer: pixelBuffer)
                if let cg = ciContext.createCGImage(ci, from: CGRect(x: 0, y: 0, width: w, height: h)) {
                    ctx.interpolationQuality = .none
                    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            anchorAtZeroIfNeeded(&c, frame: pb, pts: pts)
            enqueueFrame(pb, pts: pts)
        }
        if ts >= c.startMs + segmentMs - 1 { try closeCurrent() } else { current = c }
    }

    private func anchorAtZeroIfNeeded(_ c: inout Active, frame: CVPixelBuffer, pts: CMTime) {
        guard c.needsZeroAnchor else { return }
        c.needsZeroAnchor = false
        current = c
        if pts > .zero { enqueueFrame(frame, pts: .zero) }
    }

    private func open(stem: String, startMs: Int64, width: Int, height: Int, encrypt: Bool) throws -> Active {
        let fm = FileManager.default
        let videos = videosDir()
        if !fm.fileExists(atPath: videos.path) { try? fm.createDirectory(at: videos, withIntermediateDirectories: true) }
        let outURL: URL?
        let memory: HEVCSegmentMemoryOutput?
        let writer: AVAssetWriter
        if encrypt {
            // Encode in memory: only the sealed envelope reaches disk (see closeCurrent).
            let output = HEVCSegmentMemoryOutput()
            writer = HEVCSegmentMemoryOutput.makeWriter(delivering: output)
            memory = output
            outURL = nil
        } else {
            let url = url(forStem: stem, encrypt: false)
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            // Leave network optimization off: it holds the movie header until finishWriting,
            // which keeps the live segment at 0 bytes and unreadable while recording.
            writer.shouldOptimizeForNetworkUse = false
            // Short fragment interval improves live readability at the cost of a few more moofs
            writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
            memory = nil
            outURL = url
        }
        let settings = Self.outputSettings(width: width, height: height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        if input.responds(to: Selector(("setPerformsMultiPassEncodingIfSupported:"))) {
            input.performsMultiPassEncodingIfSupported = false
        }
        writer.add(input)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        // Start writing immediately so the container header is present as soon as the
        // segment opens. This allows AVAsset readers to access frames while recording.
        _ = writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        // Do not register a perpetual readiness callback here; we'll request callbacks
        // only when frames are pending and the input is back-pressured.
        return Active(stem: stem, startMs: startMs, encrypt: encrypt, width: width, height: height, writer: writer, input: input, adaptor: adaptor, started: true, outURL: outURL, memory: memory, needsZeroAnchor: memory != nil)
    }

    private static func outputSettings(width: Int, height: Int) -> [String: Any] {
        let rateControl: [String: Any] = supportsQualityMode
            ? [AVVideoQualityKey: quality]
            : [AVVideoAverageBitRateKey: fallbackBitrate]
        return compressionSettings(width: width, height: height, rateControl: rateControl)
    }

    private static func compressionSettings(width: Int, height: Int, rateControl: [String: Any]) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAllowFrameReorderingKey: false, // no B-frames: segments stay readable while recording
            AVVideoMaxKeyFrameIntervalKey: maxKeyFrameInterval,
            AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel
        ]
        compression.merge(rateControl) { _, new in new }
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    /// AVAssetWriterInput raises on unsupported compression properties, so probe once
    /// before relying on quality-based rate control.
    private static let supportsQualityMode: Bool = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hevc-probe-\(UUID().uuidString).mov")
        let settings = compressionSettings(width: 1280, height: 720, rateControl: [AVVideoQualityKey: quality])
        return (try? AVAssetWriter(outputURL: url, fileType: .mov))?.canApply(outputSettings: settings, forMediaType: .video) == true
    }()

    private func closeCurrent() throws {
        guard let c = current else { return }
        defer {
            awaitingCallback = false
            current = nil
        }
        // Stop accepting new frames and finish
        c.input.markAsFinished()
        clearPendingFrames()
        let g = DispatchGroup(); g.enter(); c.writer.finishWriting { g.leave() }; g.wait()
        guard c.writer.status == .completed else {
            throw c.writer.error ?? NSError(domain: "TimeScroll.HEVC", code: 1, userInfo: [NSLocalizedDescriptionKey: "Video writer did not finish; live file retained."])
        }
        if let memory = c.memory {
            saveUnsavedSegments()
            let video = memory.takeData()
            guard !video.isEmpty else { return }
            let segment = UnsavedSegment(stem: c.stem, startMs: c.startMs, width: c.width, height: c.height, video: video)
            do {
                try save(segment)
            } catch {
                // Keep the segment in memory and retry; its encrypted posters stay as the fallback.
                retainUnsaved(segment)
                throw error
            }
        }
        // After a segment is sealed/closed, remove posters for rows in this segment window.
        onSegmentClosed(c.stem, c.startMs, c.startMs + segmentMs - 1)
    }

    /// Seals and writes one in-memory segment, then reads it back to confirm what is on disk.
    private func save(_ segment: UnsavedSegment) throws {
        let blob = try seal(segment.video, segment.startMs, segment.width, segment.height)
        let dest = url(forStem: segment.stem, encrypt: true)
        try StoragePaths.withSecurityScope {
            try blob.write(to: dest, options: .atomic)
            guard try Data(contentsOf: dest) == blob else {
                throw NSError(domain: "TimeScroll.HEVC", code: 2, userInfo: [NSLocalizedDescriptionKey: "Encrypted segment verification failed."])
            }
        }
    }

    private func retainUnsaved(_ segment: UnsavedSegment) {
        unsavedSegments.append(segment)
        if unsavedSegments.count > Self.maxUnsavedSegments {
            let dropped = unsavedSegments.removeFirst()
            fputs("[HEVC] dropped unsaved encrypted segment \(dropped.startMs) after repeated failures\n", stderr)
        }
    }

    private func saveUnsavedSegments() {
        guard !unsavedSegments.isEmpty else { return }
        let pending = unsavedSegments
        unsavedSegments = []
        for segment in pending {
            do {
                try save(segment)
                onSegmentClosed(segment.stem, segment.startMs, segment.startMs + segmentMs - 1)
            } catch {
                retainUnsaved(segment)
            }
        }
    }

    /// Test hook: segments waiting for a successful write.
    var unsavedSegmentCount: Int { queue.sync { unsavedSegments.count } }

    // MARK: - Queue/Drain
    private func enqueueFrame(_ pb: CVPixelBuffer, pts: CMTime) {
        // Enqueue the pixel buffer; ARC keeps it alive until popped
        pendingFrames.append(QueuedFrame(pb: pb, pts: pts))
        drainIfPossible()
    }

    private func drainIfPossible() {
        guard let c = current else { return }
        drainPending(for: c.input, adaptor: c.adaptor)
    }

    private func drainPending(for input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
        if draining { return }
        if pendingFrames.isEmpty { return }
        draining = true
        while input.isReadyForMoreMediaData, let f = pendingFrames.popFirst() {
            _ = adaptor.append(f.pb, withPresentationTime: f.pts)
        }
        draining = false
        if !pendingFrames.isEmpty { scheduleCallbackIfNeeded(for: input, adaptor: adaptor) }
    }

    private func clearPendingFrames() {
        pendingFrames.removeAll()
    }

    private func scheduleCallbackIfNeeded(for input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
        if awaitingCallback { return }
        awaitingCallback = true
        input.requestMediaDataWhenReady(on: queue) { [weak self, weak input] in
            guard let self = self, let input = input else { return }
            self.awaitingCallback = false
            self.drainPending(for: input, adaptor: adaptor)
        }
    }

    // Paths
    private func alignedStart(_ t: Int64) -> Int64 { (t / segmentMs) * segmentMs }
    private func url(forStem stem: String, encrypt: Bool) -> URL {
        videosDir().appendingPathComponent("\(stem).\(encrypt ? "tse" : "mov")")
    }

    private static let df: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HH-mm-ss"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static func segmentName(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(ms)/1000)
        return df.string(from: d)
    }
}
