import Foundation
import AVFoundation
import AppKit
import CoreImage

/// Utilities to extract still frames from HEVC segments.
enum HEVCFrameExtractor {
    // Reuse heavy objects
    static let ciContext = CIContext(options: nil)
    private static let df: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HH-mm-ss"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    static func image(forPath path: URL, startedAtMs: Int64, format: String, maxPixel: CGFloat? = nil) -> NSImage? {
        guard let access = VaultMediaAccess.token(for: path) else { return nil }
        let image = loadImage(forPath: path, startedAtMs: startedAtMs, format: format, maxPixel: maxPixel)
        return VaultMediaAccess.isCurrent(access, for: path) ? image : nil
    }

    private static func loadImage(forPath path: URL, startedAtMs: Int64, format: String, maxPixel: CGFloat?) -> NSImage? {
        guard format.lowercased() == "hevc" else { return nil }
        let start = segmentStart(nameStart: startFromSegmentURL(path), frameMs: startedAtMs)
        let offset = max(0, startedAtMs - start)
        let ext = path.pathExtension.lowercased()
        if ext == "mov" {
            guard let cg = copyFrame(fromMOV: path, offsetMs: offset) else { return nil }
            return downsampleCG(cg, maxPixel: maxPixel)
        } else if ext == "tse" {
            // Prefer sealed .tse if decryptable; otherwise fall back to the live .mov in Videos/
            let live = path.deletingPathExtension().appendingPathExtension("mov")
            if FileManager.default.fileExists(atPath: path.path) {
                if let cg = copyFrame(fromMOV: path, offsetMs: offset) { return downsampleCG(cg, maxPixel: maxPixel) }
                if FileManager.default.fileExists(atPath: live.path), let cg = copyFrame(fromMOV: live, offsetMs: offset) { return downsampleCG(cg, maxPixel: maxPixel) }
                return nil
            } else {
                // No sealed file yet – use the live .mov.
                guard FileManager.default.fileExists(atPath: live.path), let cg = copyFrame(fromMOV: live, offsetMs: offset) else { return nil }
                return downsampleCG(cg, maxPixel: maxPixel)
            }
        }
        return nil
    }

    private static func copyFrame(fromMOV url: URL, offsetMs: Int64) -> CGImage? {
        guard let entry = HEVCAssetCache.shared.entry(for: url) else { return nil }
        return withExtendedLifetime(entry) { copyFrame(from: entry.asset, offsetMs: offsetMs) }
    }

    private static func copyFrame(from asset: AVURLAsset, offsetMs: Int64) -> CGImage? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        func tryWith(tBefore: CMTime, tAfter: CMTime, targetMs: Int64, extraNudges: [Int64] = []) -> CGImage? {
            gen.requestedTimeToleranceBefore = tBefore
            gen.requestedTimeToleranceAfter  = tAfter
            let t = CMTime(value: CMTimeValue(max(0, targetMs)), timescale: 1000)
            if let cg = try? gen.copyCGImage(at: t, actualTime: nil) { return cg }
            for n in extraNudges {
                let tt = CMTime(value: CMTimeValue(max(0, targetMs + n)), timescale: 1000)
                if let cg = try? gen.copyCGImage(at: tt, actualTime: nil) { return cg }
            }
            return nil
        }
        // A live segment's newest frame is only written once the next frame arrives. Past the
        // readable duration, fail instead of returning the previous frame under this timestamp.
        let targetMs = offsetMs
        let dur = asset.duration
        if dur.isNumeric && dur.isValid {
            let durMs = Int64((CMTimeGetSeconds(dur) * 1000.0).rounded(.down))
            if targetMs >= durMs { return nil }
        }
        // Pass 1: exact
        if let cg = tryWith(tBefore: .zero, tAfter: .zero, targetMs: targetMs) { return cg }
        // Pass 2: nudge around (covers B-frame rounding and nearby flush)
        let nudges1: [Int64] = [-2000, -1000, -500, -200, -50, -30, -10, 10]
        if let cg = tryWith(tBefore: .zero, tAfter: .zero, targetMs: targetMs, extraNudges: nudges1) { return cg }
        // Pass 3: widen tolerance to accept nearest available sample up to 800ms earlier and 200ms after
        let before = CMTime(value: 800, timescale: 1000) // 0.8s
        let after  = CMTime(value: 200, timescale: 1000) // 0.2s
        if let cg = tryWith(tBefore: before, tAfter: after, targetMs: targetMs) { return cg }
        // Pass 4: step back in 100ms chunks up to 2s
        var step: Int64 = 100
        while step <= 2000 {
            if let cg = tryWith(tBefore: before, tAfter: after, targetMs: max(0, targetMs - step)) { return cg }
            step += 100
        }
        return nil
    }

    /// Segments are one minute long and start on the minute.
    static let segmentDurationMs: Int64 = 60_000

    /// When the segment holding the frame at `frameMs` starts. The file name says so in the
    /// local time of the day it was recorded, which reads back wrong once the Mac's time zone has
    /// changed, and twice a year names two different hours alike. A start read from the name is
    /// used only when the frame falls inside the minute it gives; otherwise the start is the
    /// minute the frame is in, which is where the recorder put it.
    static func segmentStart(nameStart: Int64?, frameMs: Int64) -> Int64 {
        guard let nameStart else { return frameMs }
        if (0..<segmentDurationMs).contains(frameMs - nameStart) { return nameStart }
        return (frameMs / segmentDurationMs) * segmentDurationMs
    }

    static func startFromSegmentURL(_ url: URL) -> Int64? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("seg-") else { return nil }
        let raw = String(name.dropFirst(4))
        let ts = String(raw.prefix(19))
        if let d = df.date(from: ts) { return Int64(d.timeIntervalSince1970 * 1000) }
        return nil
    }

    private static func formatStart(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(ms)/1000)
        return df.string(from: d)
    }
}

// High-quality, background-safe downsample using Core Image Lanczos; avoids AppKit drawing off-main.
private func downsampleCG(_ cg: CGImage, maxPixel: CGFloat?) -> NSImage {
    guard let limit = maxPixel else { return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
    let w = CGFloat(cg.width), h = CGFloat(cg.height)
    let maxEdge = max(w, h)
    if maxEdge <= limit {
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    let scale = limit / maxEdge
    let outW = Int((w * scale).rounded())
    let outH = Int((h * scale).rounded())
    let ci = CIImage(cgImage: cg)
    let filter = CIFilter(name: "CILanczosScaleTransform")!
    filter.setValue(ci, forKey: kCIInputImageKey)
    filter.setValue(scale, forKey: kCIInputScaleKey)
    filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
    let ctx = HEVCFrameExtractor.ciContext
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let outCI = filter.outputImage,
          let outCG = ctx.createCGImage(outCI, from: CGRect(x: 0, y: 0, width: outW, height: outH), format: CIFormat.RGBA8, colorSpace: colorSpace) else {
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    return NSImage(cgImage: outCG, size: NSSize(width: outW, height: outH))
}
