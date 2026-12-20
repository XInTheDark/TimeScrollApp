import SwiftUI
import AppKit

/// The preview popover that follows the cursor along the timeline: when it opens, moves and
/// closes, and what it loads into it.
@MainActor
final class TimelineHoverPreviewController {
    private let popover = NSPopover()
    private var lastPreviewIndex: Int? = nil
    private var hoverThrottle: Date = .distantPast
    private var loadingTimer: DispatchWorkItem?
    private var previewDebounce: DispatchWorkItem?
    private var pendingPreviewIndex: Int? = nil
    private var previewViewModel = HoverPreviewViewModel()

    /// Shows the preview for the row at `index`, or moves an open one to `point` (in `view`).
    /// `meta` is asked again when the debounced load runs, since the rows may have changed.
    func hover(index idx: Int, at p: NSPoint, in view: NSView, meta: @escaping (Int) -> SnapshotMeta?) {
        // Throttle popover repositioning
        let now = Date()
        let shouldReposition = now.timeIntervalSince(hoverThrottle) >= 0.05

        // Show or reposition popover at mouse location
        if !popover.isShown {
            showPopover(at: p, in: view)
            hoverThrottle = now
        } else if shouldReposition {
            // Move the open popover instead of closing and rebuilding it on every mouse move.
            popover.positioningRect = popoverAnchor(at: p, in: view)
            hoverThrottle = now
        }

        // Debounce switching to new preview index
        if pendingPreviewIndex != idx {
            pendingPreviewIndex = idx
            previewDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard self.pendingPreviewIndex == idx else { return }
                self.lastPreviewIndex = idx
                guard let meta = meta(idx) else { return }
                self.loadPreview(for: idx, meta: meta)
            }
            previewDebounce = work
            // If this is the first preview, show immediately; otherwise debounce
            let delay: Double = lastPreviewIndex == nil ? 0 : 0.12
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// The cursor is over nothing that has a preview.
    func close() {
        previewDebounce?.cancel()
        popover.performClose(nil)
        lastPreviewIndex = nil
        pendingPreviewIndex = nil
    }

    func dismiss() {
        // Called for every scroll tick; do nothing unless a preview is open or pending.
        guard popover.isShown || lastPreviewIndex != nil || pendingPreviewIndex != nil else { return }
        popover.performClose(nil)
        lastPreviewIndex = nil
        pendingPreviewIndex = nil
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
        NSSize(width: SessionHoverContent.width, height: HoverPreviewViewModel.baseHeight + (previewViewModel.sessionContent?.height ?? 0))
    }

    private func popoverAnchor(at point: NSPoint, in view: NSView) -> NSRect {
        let clampedX = max(0, min(view.bounds.width - 1, point.x))
        return NSRect(x: clampedX, y: 0, width: 1, height: 1)
    }

    private func loadPreview(for index: Int, meta: SnapshotMeta) {
        let url = URL(fileURLWithPath: meta.path)
        let ext = url.pathExtension.lowercased()

        // Cancel any pending loading timer
        loadingTimer?.cancel()
        loadingTimer = nil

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
            date: date,
            isLoading: meta.captureKind != .audio
        )

        if let bundleId = meta.appBundleId,
           AppIconCache.shared.needsLoad(for: bundleId) {
            AppIconCache.shared.loadIconAsync(for: bundleId) { [weak self] icon in
                guard let self = self, self.lastPreviewIndex == index else { return }
                guard let icon else { return }
                self.previewViewModel.appIcon = icon
            }
        }

        if meta.captureKind == .audio {
            previewViewModel.setLoading(false)
            return
        }

        // After 500ms, if still no image, show "No preview"
        let timer = DispatchWorkItem { [weak self] in
            guard let self = self, self.lastPreviewIndex == index else { return }
            self.previewViewModel.setLoading(false)
        }
        loadingTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: timer)

        func loadMainImage() {
            ThumbnailCache.shared.thumbnailAsync(for: url, maxPixel: 220) { [weak self] img in
                guard let self = self, self.lastPreviewIndex == index else { return }
                self.loadingTimer?.cancel()
                self.previewViewModel.setThumbnail(img)
            }
        }

        func loadVideoFrame() {
            ThumbnailCache.shared.hevcThumbnail(for: url, startedAtMs: meta.startedAtMs, maxPixel: 220) { [weak self] img in
                guard let self = self, self.lastPreviewIndex == index else { return }
                if let img = img {
                    self.loadingTimer?.cancel()
                    self.previewViewModel.setThumbnail(img)
                } else {
                    loadMainImage()
                }
            }
        }

        // Prefer poster thumbnail
        if let t = meta.thumbPath {
            ThumbnailCache.shared.thumbnailAsync(for: URL(fileURLWithPath: t), maxPixel: 220) { [weak self] img in
                guard let self = self, self.lastPreviewIndex == index else { return }
                if let img = img {
                    self.loadingTimer?.cancel()
                    self.previewViewModel.setThumbnail(img)
                } else if ["mov","mp4","tse"].contains(ext) {
                    loadVideoFrame()
                } else {
                    loadMainImage()
                }
            }
            return
        }

        // Video: use HEVC extractor
        if ["mov","mp4","tse"].contains(ext) {
            loadVideoFrame()
            return
        }

        // Image: use async thumbnail
        loadMainImage()
    }
}
