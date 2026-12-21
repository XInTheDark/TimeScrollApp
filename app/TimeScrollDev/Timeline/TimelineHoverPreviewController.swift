import SwiftUI
import AppKit

/// The preview popover that follows the cursor along the timeline: when it opens, moves and
/// closes, and what it loads into it.
@MainActor
final class TimelineHoverPreviewController {
    private let popover = NSPopover()
    private var lastPreviewKey: String? = nil
    private var pendingPreviewKey: String? = nil
    private var loadGeneration: UInt64 = 0
    private var hoverThrottle: Date = .distantPast
    private var loadingTimer: DispatchWorkItem?
    private var previewDebounce: DispatchWorkItem?
    private var previewViewModel = HoverPreviewViewModel()

    /// Shows the preview for the row at `index`, or moves an open one to `point` (in `view`).
    /// `meta` is asked again when the debounced load runs, since the rows may have changed.
    func hover(index idx: Int, at p: NSPoint, in view: NSView, displayName: @escaping (SnapshotMeta) -> String? = { _ in nil }, meta: @escaping (Int) -> SnapshotMeta?) {
        repositionOrShow(at: p, in: view)

        let key = "single:\(idx)"
        if pendingPreviewKey != key {
            pendingPreviewKey = key
            previewDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.pendingPreviewKey == key else { return }
                self.lastPreviewKey = key
                guard let meta = meta(idx) else { return }
                self.loadPreview(meta: meta, displayName: displayName(meta))
            }
            previewDebounce = work
            let delay: Double = lastPreviewKey == nil ? 0 : 0.12
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Shows a side-by-side preview for all active displays at `timeMs` while browsing in `All` mode.
    func hoverMultiDisplay(frames: [ResolvedDisplayFrame],
                           at p: NSPoint,
                           in view: NSView,
                           timeMs: Int64,
                           highlightedDisplayKey: String?,
                           resolveFrames: @escaping () -> [ResolvedDisplayFrame]) {
        repositionOrShow(at: p, in: view)

        let signature = frames.prefix(4).map { "\($0.display.key):\($0.meta.id)" }.joined(separator: "|")
        let key = "multi:\(signature):\(highlightedDisplayKey ?? "")"
        if pendingPreviewKey != key {
            pendingPreviewKey = key
            previewDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.pendingPreviewKey == key else { return }
                self.lastPreviewKey = key
                let currentFrames = resolveFrames()
                guard currentFrames.count > 1 else {
                    if let first = currentFrames.first {
                        self.loadPreview(meta: first.meta, displayName: first.label)
                    }
                    return
                }
                self.loadMultiDisplayPreview(frames: currentFrames, timeMs: timeMs, highlightedDisplayKey: highlightedDisplayKey)
            }
            previewDebounce = work
            let delay: Double = lastPreviewKey == nil ? 0 : 0.12
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func repositionOrShow(at p: NSPoint, in view: NSView) {
        let now = Date()
        let shouldReposition = now.timeIntervalSince(hoverThrottle) >= 0.05

        if !popover.isShown {
            showPopover(at: p, in: view)
            hoverThrottle = now
        } else if shouldReposition {
            popover.positioningRect = popoverAnchor(at: p, in: view)
            hoverThrottle = now
        }
    }

    /// The cursor is over nothing that has a preview.
    func close() {
        previewDebounce?.cancel()
        loadingTimer?.cancel()
        loadingTimer = nil
        loadGeneration &+= 1
        popover.performClose(nil)
        lastPreviewKey = nil
        pendingPreviewKey = nil
    }

    func dismiss() {
        // Called for every scroll tick; do nothing unless a preview is open or pending.
        guard popover.isShown || lastPreviewKey != nil || pendingPreviewKey != nil else { return }
        popover.performClose(nil)
        lastPreviewKey = nil
        pendingPreviewKey = nil
        loadGeneration &+= 1
        loadingTimer?.cancel()
        loadingTimer = nil
        previewDebounce?.cancel()
        previewDebounce = nil
    }

    /// Adds the session summary under the thumbnail while the cursor is on a session band.
    func setSession(_ session: ActivitySession?) {
        guard previewViewModel.session != session else { return }
        let icons = Dictionary(uniqueKeysWithValues: (session?.apps ?? []).compactMap { app in
            app.bundleId.flatMap { id in AppIconCache.shared.cachedIcon(for: id).map { (id, $0) } }
        })
        previewViewModel.setSession(session, icons: icons)
        if popover.isShown { popover.contentSize = hoverPopoverSize }
        guard let session else { return }
        for bundleId in session.apps.compactMap(\.bundleId) where AppIconCache.shared.needsLoad(for: bundleId) {
            AppIconCache.shared.loadIconAsync(for: bundleId) { [weak self] icon in
                guard let self, let icon, self.previewViewModel.session == session else { return }
                self.previewViewModel.sessionIcons[bundleId] = icon
            }
        }
    }

    private func showPopover(at point: NSPoint, in view: NSView) {
        if popover.contentViewController == nil {
            // Built once; the view model drives every later update.
            let host = NSHostingView(rootView: HoverPreviewView(viewModel: previewViewModel))
            host.frame = NSRect(origin: .zero, size: hoverPopoverSize)
            let controller = NSViewController()
            controller.view = host
            popover.contentViewController = controller
            popover.behavior = .transient
            popover.animates = false
        }
        popover.contentSize = hoverPopoverSize
        // This view is flipped, so .minY is the top edge: the preview opens above the timeline.
        popover.show(relativeTo: popoverAnchor(at: point, in: view), of: view, preferredEdge: .minY)
        // If AppKit still has to place it over the timeline, let the mouse pass through
        // so the popover does not trigger mouseExited and close itself.
        popover.contentViewController?.view.window?.ignoresMouseEvents = true
    }

    private var hoverPopoverSize: NSSize {
        NSSize(width: previewViewModel.popoverWidth, height: previewViewModel.popoverHeight)
    }

    private func popoverAnchor(at point: NSPoint, in view: NSView) -> NSRect {
        let clampedX = max(0, min(view.bounds.width - 1, point.x))
        return NSRect(x: clampedX, y: 0, width: 1, height: 1)
    }

    private func loadMultiDisplayPreview(frames: [ResolvedDisplayFrame], timeMs: Int64, highlightedDisplayKey: String?) {
        loadingTimer?.cancel()
        loadingTimer = nil
        loadGeneration &+= 1
        let gen = loadGeneration

        let items = frames.map { frame -> MultiDisplayHoverItem in
            let cachedIcon = frame.meta.appBundleId.flatMap { AppIconCache.shared.cachedIcon(for: $0) }
            return MultiDisplayHoverItem(
                id: frame.display.key,
                label: frame.label,
                appName: frame.meta.appName ?? frame.meta.appBundleId ?? "Unknown",
                appIcon: cachedIcon,
                thumbnail: nil,
                isLoading: true,
                isHighlighted: frame.display.key == highlightedDisplayKey
            )
        }
        previewViewModel.updateMultiDisplay(items: items, date: Date(timeIntervalSince1970: TimeInterval(timeMs) / 1000))
        if popover.isShown { popover.contentSize = hoverPopoverSize }

        let visibleFrames = Array(frames.prefix(4))
        let timer = DispatchWorkItem { [weak self] in
            guard let self = self, self.loadGeneration == gen else { return }
            for frame in visibleFrames {
                self.previewViewModel.setMultiDisplayLoading(false, for: frame.display.key)
            }
        }
        loadingTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: timer)

        for frame in visibleFrames {
            let key = frame.display.key
            let meta = frame.meta
            if let bundleId = meta.appBundleId, AppIconCache.shared.needsLoad(for: bundleId) {
                AppIconCache.shared.loadIconAsync(for: bundleId) { [weak self] icon in
                    guard let self = self, self.loadGeneration == gen, let icon else { return }
                    self.previewViewModel.setMultiDisplayAppIcon(icon, for: key)
                }
            }
            loadThumbnail(for: meta, maxPixel: 180) { [weak self] img in
                guard let self = self, self.loadGeneration == gen else { return }
                self.previewViewModel.setMultiDisplayThumbnail(img, for: key)
            }
        }
    }

    private func loadPreview(meta: SnapshotMeta, displayName: String?) {
        loadingTimer?.cancel()
        loadingTimer = nil
        loadGeneration &+= 1
        let gen = loadGeneration

        let date = Date(timeIntervalSince1970: TimeInterval(meta.startedAtMs)/1000)
        let initialIcon: NSImage? = {
            if let bundleId = meta.appBundleId {
                return AppIconCache.shared.cachedIcon(for: bundleId)
            }
            if meta.captureKind == .audio {
                return NSImage(systemSymbolName: meta.audioSourceKind?.systemImage ?? meta.captureKind.systemImage,
                               accessibilityDescription: meta.audioSourceKind?.displayName ?? meta.captureKind.displayName)
            }
            return nil
        }()

        previewViewModel.update(
            thumbnail: nil,
            appIcon: initialIcon,
            appName: meta.appName ?? meta.audioSourceKind?.displayName ?? meta.appBundleId ?? "Unknown",
            displayName: displayName,
            date: date,
            isLoading: meta.captureKind != .audio
        )
        if popover.isShown { popover.contentSize = hoverPopoverSize }

        if let bundleId = meta.appBundleId,
           AppIconCache.shared.needsLoad(for: bundleId) {
            AppIconCache.shared.loadIconAsync(for: bundleId) { [weak self] icon in
                guard let self = self, self.loadGeneration == gen else { return }
                guard let icon else { return }
                self.previewViewModel.appIcon = icon
            }
        }

        if meta.captureKind == .audio {
            previewViewModel.setLoading(false)
            return
        }

        let timer = DispatchWorkItem { [weak self] in
            guard let self = self, self.loadGeneration == gen else { return }
            self.previewViewModel.setLoading(false)
        }
        loadingTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: timer)

        loadThumbnail(for: meta, maxPixel: 220) { [weak self] img in
            guard let self = self, self.loadGeneration == gen else { return }
            self.loadingTimer?.cancel()
            self.previewViewModel.setThumbnail(img)
        }
    }

    private func loadThumbnail(for meta: SnapshotMeta, maxPixel: CGFloat, completion: @escaping @MainActor (NSImage?) -> Void) {
        let url = URL(fileURLWithPath: meta.path)
        let ext = url.pathExtension.lowercased()

        func loadMainImage() {
            ThumbnailCache.shared.thumbnailAsync(for: url, maxPixel: maxPixel) { img in
                completion(img)
            }
        }

        func loadVideoFrame() {
            ThumbnailCache.shared.hevcThumbnail(for: url, startedAtMs: meta.startedAtMs, maxPixel: maxPixel) { img in
                if let img = img {
                    completion(img)
                } else {
                    loadMainImage()
                }
            }
        }

        if let t = meta.thumbPath {
            ThumbnailCache.shared.thumbnailAsync(for: URL(fileURLWithPath: t), maxPixel: maxPixel) { img in
                if let img = img {
                    completion(img)
                } else if ["mov", "mp4", "tse"].contains(ext) {
                    loadVideoFrame()
                } else {
                    loadMainImage()
                }
            }
            return
        }

        if ["mov", "mp4", "tse"].contains(ext) {
            loadVideoFrame()
            return
        }

        loadMainImage()
    }
}
