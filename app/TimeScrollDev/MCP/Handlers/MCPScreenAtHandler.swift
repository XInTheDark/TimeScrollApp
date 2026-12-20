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
    }

    static let ocrCharacterLimit = 50_000
    let sources: Sources

    func reply(to request: MCPBridge.ScreenAtRequest) -> MCPBridge.ScreenAtReply {
        var reply = MCPBridge.ScreenAtReply(requestedTime: MCPTime.iso(request.timeMs))
        let before = sources.captureAtOrBefore(request.timeMs)
        guard let capture = before, let unchanged = standsFor(capture, request: request) else {
            reply.nearestBefore = before.map { MCPTime.iso($0.startedAtMs) }
            reply.nearestAfter = sources.captureAfter(request.timeMs).map { MCPTime.iso($0.startedAtMs) }
            return reply
        }
        reply.screen = .init(time: MCPTime.iso(capture.startedAtMs),
                             link: TimeScrollLink.moment(capture.startedAtMs),
                             secondsFromRequest: Int((request.timeMs - capture.startedAtMs) / 1000),
                             screenUnchanged: unchanged,
                             app: capture.appName ?? capture.appBundleId ?? "Unknown",
                             place: sources.place(capture),
                             ocrText: String(sources.text(capture).prefix(Self.ocrCharacterLimit)),
                             imageJPEG: request.includeImage ? sources.imageJPEG(capture, request.imageMaxPixel) : nil)
        return reply
    }

    /// Nil when the capture is too old to stand for the requested time; otherwise whether it
    /// counts only because the screen did not change.
    private func standsFor(_ capture: ScreenCaptureRef, request: MCPBridge.ScreenAtRequest) -> Bool? {
        if request.timeMs - capture.startedAtMs <= Int64(request.toleranceSeconds) * 1000 { return false }
        return sources.captureRan(capture.startedAtMs, request.timeMs) ? true : nil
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
            })
    }
}
