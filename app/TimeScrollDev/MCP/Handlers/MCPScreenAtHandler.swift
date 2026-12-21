import Foundation

/// Answers `get_screen_at`: the last screen captured at or before a time.
///
/// A capture after the time is never returned, since it was not on screen yet. A capture older
/// than the tolerance still counts when capture kept running from then until the time: TimeScroll
/// only stores a screen when it changes, so nothing newer means the screen stayed the same.
struct MCPScreenAtHandler {
    /// Where the answer comes from; replaced in tests.
    struct Sources {
        var captureAtOrBefore: (Int64) -> ScreenCaptureRef?
        var captureAfter: (Int64) -> ScreenCaptureRef?
        /// Whether capture ran without a break over `[fromMs, toMs]`.
        var captureRan: (_ fromMs: Int64, _ toMs: Int64) -> Bool
        var text: (ScreenCaptureRef) -> String
        /// The page, file or window in front, or nil when the user has not allowed that over MCP.
        var place: (ScreenCaptureRef) -> MCPBridge.Place?
        var imageJPEG: (ScreenCaptureRef, _ maxPixel: Int?) -> Data?
        /// Multi-display lookup returning the latest capture per active display at or before `timeMs`.
        var capturesByDisplayAtOrBefore: ((Int64) -> [ScreenCaptureRef])? = nil
        /// Display key to human-readable label map for multi-display responses.
        var displayLabels: () -> [String: String] = { [:] }
        var nowMs: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    }

    /// The most the tool allows; a request from a helper that asks for more is held to it.
    static let maxToleranceSeconds = 3_600

    static let ocrCharacterLimit = 50_000
    let sources: Sources

    func reply(to request: MCPBridge.ScreenAtRequest) -> MCPBridge.ScreenAtReply {
        var reply = MCPBridge.ScreenAtReply(requestedTime: MCPTime.iso(request.timeMs))
        let candidates: [ScreenCaptureRef]
        if let multi = sources.capturesByDisplayAtOrBefore {
            candidates = multi(request.timeMs)
        } else if let single = sources.captureAtOrBefore(request.timeMs) {
            candidates = [single]
        } else {
            candidates = []
        }

        let standing: [(capture: ScreenCaptureRef, unchanged: Bool)] = candidates.compactMap { capture in
            guard let unchanged = standsFor(capture, request: request) else { return nil }
            return (capture, unchanged)
        }

        guard !standing.isEmpty else {
            let latestBefore = candidates.max(by: { $0.startedAtMs < $1.startedAtMs }) ?? sources.captureAtOrBefore(request.timeMs)
            reply.nearestBefore = latestBefore.map { MCPTime.iso($0.startedAtMs) }
            reply.nearestAfter = sources.captureAfter(request.timeMs).map { MCPTime.iso($0.startedAtMs) }
            return reply
        }

        // Most recent capture leads as `reply.screen` for backwards compatibility with single-screen clients;
        // any additional simultaneous displays follow in `additionalScreens`.
        let ordered = standing.sorted { lhs, rhs in
            if lhs.capture.startedAtMs != rhs.capture.startedAtMs {
                return lhs.capture.startedAtMs > rhs.capture.startedAtMs
            }
            return lhs.capture.id > rhs.capture.id
        }
        let isMultiDisplay = ordered.count > 1
        let labels = isMultiDisplay ? sources.displayLabels() : [:]

        func buildScreen(_ entry: (capture: ScreenCaptureRef, unchanged: Bool)) -> MCPBridge.ScreenAtReply.Screen {
            let capture = entry.capture
            let displayLabel: String? = isMultiDisplay
                ? (capture.displayKey.flatMap { labels[$0] } ?? capture.displayKey)
                : nil
            return .init(
                time: MCPTime.iso(capture.startedAtMs),
                link: TimeScrollLink.moment(capture.startedAtMs),
                secondsFromRequest: Int((request.timeMs - capture.startedAtMs) / 1000),
                screenUnchanged: entry.unchanged,
                app: capture.appName ?? capture.appBundleId ?? "Unknown",
                display: displayLabel,
                place: sources.place(capture),
                ocrText: String(sources.text(capture).prefix(Self.ocrCharacterLimit)),
                imageJPEG: request.includeImage ? sources.imageJPEG(capture, request.imageMaxPixel) : nil
            )
        }

        reply.screen = buildScreen(ordered[0])
        if ordered.count > 1 {
            reply.additionalScreens = ordered.dropFirst().map(buildScreen)
        }
        return reply
    }

    /// Nil when the capture is too old to stand for the requested time; otherwise whether it
    /// counts only because the screen did not change.
    private func standsFor(_ capture: ScreenCaptureRef, request: MCPBridge.ScreenAtRequest) -> Bool? {
        let toleranceMs = Int64(min(max(0, request.toleranceSeconds), Self.maxToleranceSeconds)) * 1000
        if request.timeMs - capture.startedAtMs <= toleranceMs { return false }
        // Capture still running says the screen is unchanged up to now, and nothing about a time
        // that hasn't come yet.
        let nowMs = sources.nowMs()
        guard request.timeMs - nowMs <= toleranceMs else { return nil }
        return sources.captureRan(capture.startedAtMs, min(request.timeMs, nowMs)) ? true : nil
    }
}

extension MCPScreenAtHandler {
    /// Reads the app's database. The reply is dropped if the vault locked while it was built.
    static func liveReply(to request: MCPBridge.ScreenAtRequest) -> MCPBridge.ScreenAtReply {
        let accessURL = StoragePaths.dbURL()
        guard let access = VaultMediaAccess.token(for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        let reply = MCPScreenAtHandler(sources: .live(includePlaces: TimeWarpSettings.isIncludedInMCP())).reply(to: request)
        guard VaultMediaAccess.isCurrent(access, for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        return reply
    }
}

extension MCPScreenAtHandler.Sources {
    static func live(includePlaces: Bool) -> Self {
        Self(
            captureAtOrBefore: { (try? DB.shared.screenCapture(atOrBeforeMs: $0)) ?? nil },
            captureAfter: { (try? DB.shared.screenCapture(afterMs: $0)) ?? nil },
            captureRan: { (try? DB.shared.captureRan(fromMs: $0, toMs: $1)) ?? false },
            text: { (try? DB.shared.textContent(snapshotId: $0.id)).flatMap { $0 } ?? "" },
            place: { capture in
                guard includePlaces, let app = capture.appBundleId,
                      let record = (try? DB.shared.timeWarpFrontItem(atMs: capture.startedAtMs, appBundleId: app)) ?? nil else { return nil }
                return MCPPlacesAnnotator.place(kind: record.kind, value: record.value, title: record.title)
            },
            imageJPEG: { capture, maxPixel in
                SearchFacade.imageJPEG(path: capture.path, startedAtMs: capture.startedAtMs, maxPixel: maxPixel)
            },
            capturesByDisplayAtOrBefore: { (try? DB.shared.screenCapturesByDisplay(atOrBeforeMs: $0)) ?? [] },
            displayLabels: {
                let displays = (try? DB.shared.allDisplays()) ?? []
                return DisplayInfo.labels(for: displays)
            })
    }
}
