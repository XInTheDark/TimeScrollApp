import Foundation
import SwiftUI
import AppKit

@MainActor
final class TimelineModel: ObservableObject {
    // Filters
    @Published var query: String = ""
    @Published var selectedAppBundleIds: Set<String> = []
    @Published var selectedCaptureKinds: Set<CaptureKind> = []
    @Published var selectedAudioSourceKinds: Set<AudioSourceKind> = []
    @Published var startMs: Int64? = nil
    @Published var endMs: Int64? = nil

    // Data
    @Published private(set) var metas: [SnapshotMeta] = [] { // DESC by time
        didSet { dataRevision &+= 1 }
    }
    private(set) var dataRevision: UInt64 = 0
    @Published private(set) var segments: [TimelineSegment] = [] // chronological
    @Published var selectedIndex: Int = -1
    @Published var jumpToEndToken: Int = 0

    // Zoom + UI state
    @AppStorage("ui.timeline.msPerPoint") var msPerPoint: Double = 60_000
    @AppStorage("ui.timeline.followLatest") var followLatest: Bool = false
    @AppStorage("ui.overlay.offsetX") var overlayOffsetX: Double = 0
    @AppStorage("ui.overlay.offsetY") var overlayOffsetY: Double = 220

    // Hover state (for preview)
    @Published var hoverTimeMs: Int64? = nil
    @Published var playbackTimeMs: Int64? = nil
    @Published var isLoading: Bool = false

    private var requestToken: Int = 0

    let dayCalendar = DayCalendarController()

    // Paging: the timeline holds a window of rows and extends it as the user scrolls back.
    nonisolated static let pageSize = 1000
    static let minMsPerPoint: Double = 100             // 100ms per pt at max zoom-in
    static let maxMsPerPoint: Double = 300_000         // 5m per pt at max zoom-out (keeps things "pretty small")
    @Published private(set) var hasMoreOlder: Bool = false
    private var isLoadingOlder = false
    private var activeQuery: TimelineQuery?
    /// True while showing a fixed window around an opened search result.
    private(set) var isAnchoredWindow = false
    /// Newest time the anchored window covers; captures made later cannot appear in it.
    private var anchoredWindowEndMs: Int64 = 0

    var minTimeMs: Int64 { metas.last?.startedAtMs ?? 0 }
    var maxTimeMs: Int64 { metas.first?.startedAtMs ?? 0 }
    var selected: SnapshotMeta? { metas.indices.contains(selectedIndex) ? metas[selectedIndex] : nil }

    init() {
        overlayOffsetX = 0
        overlayOffsetY = 220
    }

    func load(limit: Int = TimelineModel.pageSize) {
        requestToken &+= 1
        let token = requestToken
        isLoading = true
        isLoadingOlder = false
        Task { @MainActor in await Task.yield() }

        let previousSelectedId = selected?.id
        let q = currentQuery()

        DispatchQueue.global(qos: .userInitiated).async { [weak self, limit, q] in
            let list = q.fetch(limit: limit, offset: 0, endMs: q.endMs)
            let sorted = list.sorted { $0.startedAtMs > $1.startedAtMs }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard token == self.requestToken else { return }
                self.activeQuery = q
                self.isAnchoredWindow = false
                self.hasMoreOlder = q.supportsPaging && list.count >= limit
                self.metas = sorted
                if self.followLatest {
                    self.selectedIndex = self.metas.isEmpty ? -1 : 0
                } else if let prev = previousSelectedId,
                          let idx = self.metas.firstIndex(where: { $0.id == prev }) {
                    self.selectedIndex = idx
                } else {
                    self.selectedIndex = self.metas.isEmpty ? -1 : 0
                }
                self.refreshSegments()
                if !self.msPerPoint.isFinite || self.msPerPoint <= 0 {
                    self.msPerPoint = self.defaultMsPerPoint()
                }
                self.isLoading = false
            }
        }
    }

    /// Forgets all loaded history when the vault locks, so nothing loaded earlier can still be
    /// drawn, hovered or selected. In-flight loads are dropped; unlocking calls `load()`.
    func clearForVaultLock() {
        requestToken &+= 1
        isLoadingOlder = false
        activeQuery = nil
        isAnchoredWindow = false
        hasMoreOlder = false
        metas = []
        segments = []
        selectedIndex = -1
        hoverTimeMs = nil
        playbackTimeMs = nil
        isLoading = false
    }

    func refreshSegments() {
        // Build locally and publish once; appending to the @Published array would notify
        // observers for every segment.
        var segments: [TimelineSegment] = []
        defer { self.segments = segments }
        guard !metas.isEmpty else { return }

        let asc = metas.sorted { $0.startedAtMs < $1.startedAtMs }
        let inactivityBreakMs: Int64 = 60_000

        var current = asc[0]
        var segmentKey = TimelineSegmentKey(meta: current)
        var segStart = current.startedAtMs
        var lastEnd = resolvedEndMs(for: current)
        var nonAppAccum: Int64 = 0

        func appendCurrentSegment() {
            segments.append(
                TimelineSegment(
                    appBundleId: current.appBundleId,
                    appName: current.appName,
                    captureKind: current.captureKind,
                    audioSourceKind: current.audioSourceKind,
                    startMs: segStart,
                    endMs: max(lastEnd, segStart),
                    toleratedNonAppMs: Int64((0.10 * Double(max(0, lastEnd - segStart))).rounded(.up)),
                    actualNonAppMs: nonAppAccum
                )
            )
        }

        guard asc.count > 1 else {
            appendCurrentSegment()
            return
        }

        for index in 1..<asc.count {
            let item = asc[index]
            let itemKey = TimelineSegmentKey(meta: item)
            let previous = asc[index - 1]
            let dt = max(0, item.startedAtMs - previous.startedAtMs)

            if dt > inactivityBreakMs {
                appendCurrentSegment()
                current = item
                segmentKey = itemKey
                segStart = item.startedAtMs
                lastEnd = resolvedEndMs(for: item)
                nonAppAccum = 0
                continue
            }

            if itemKey == segmentKey {
                current = item
                lastEnd = max(lastEnd, resolvedEndMs(for: item))
                continue
            }

            let provisional = max(1, item.startedAtMs - segStart)
            let allowed = Int64((0.10 * Double(provisional)).rounded(.up))
            if nonAppAccum + dt <= allowed {
                nonAppAccum += dt
                lastEnd = max(lastEnd, resolvedEndMs(for: item))
            } else {
                appendCurrentSegment()
                current = item
                segmentKey = itemKey
                segStart = item.startedAtMs
                lastEnd = resolvedEndMs(for: item)
                nonAppAccum = 0
            }
        }

        appendCurrentSegment()
    }

    private func defaultMsPerPoint() -> Double {
        let span = max(1, Double(max(0, maxTimeMs - minTimeMs)))
        return max(span / 5000.0, 1.0)
    }

    func resolvedEndMs(for meta: SnapshotMeta) -> Int64 {
        if let endedAtMs = meta.endedAtMs {
            return max(meta.startedAtMs, endedAtMs)
        }
        if let audioDurationMs = meta.audioDurationMs {
            return meta.startedAtMs + max(0, audioDurationMs)
        }
        return meta.startedAtMs
    }

    func audioMeta(overlapping timeMs: Int64) -> SnapshotMeta? {
        metas.first { meta in
            meta.captureKind == .audio && timeMs >= meta.startedAtMs && timeMs <= resolvedEndMs(for: meta)
        }
    }

    /// Called on every hover move and playback tick, so it binary-searches the time-sorted
    /// rows instead of filtering the whole window.
    func indexNearest(to timeMs: Int64,
                      preferredCaptureKind: CaptureKind? = nil,
                      visibleCaptureKinds: Set<CaptureKind>? = nil,
                      startedAtRange: ClosedRange<Int64>? = nil) -> Int? {
        guard !metas.isEmpty else { return nil }

        let allowedKinds = visibleCaptureKinds?.isEmpty == false
            ? visibleCaptureKinds!
            : Set(CaptureKind.allCases)
        let inScope: (SnapshotMeta) -> Bool = { meta in
            allowedKinds.contains(meta.captureKind) && (startedAtRange?.contains(meta.startedAtMs) ?? true)
        }
        // With nothing in scope, fall back to every row.
        let scope: (SnapshotMeta) -> Bool = metas.contains(where: inScope) ? inScope : { _ in true }

        if let preferredCaptureKind,
           let index = nearestIndex(to: timeMs, where: { scope($0) && $0.captureKind == preferredCaptureKind }) {
            return index
        }
        return nearestIndex(to: timeMs, where: scope)
    }

    /// Nearest row (by start time) matching `matches`; ties go to the newer row. `metas` is
    /// sorted newest first.
    private func nearestIndex(to timeMs: Int64, where matches: (SnapshotMeta) -> Bool) -> Int? {
        // First index whose start is at or before `timeMs`.
        var low = 0
        var high = metas.count
        while low < high {
            let mid = (low + high) / 2
            if metas[mid].startedAtMs > timeMs { low = mid + 1 } else { high = mid }
        }

        var newer = low - 1
        while newer >= 0, !matches(metas[newer]) { newer -= 1 }
        // Among rows sharing that start time, keep the first one.
        while newer > 0, metas[newer - 1].startedAtMs == metas[newer].startedAtMs, matches(metas[newer - 1]) {
            newer -= 1
        }
        var older = low
        while older < metas.count, !matches(metas[older]) { older += 1 }

        let hasNewer = newer >= 0
        let hasOlder = older < metas.count
        switch (hasNewer, hasOlder) {
        case (false, false): return nil
        case (true, false): return newer
        case (false, true): return older
        case (true, true):
            let newerDelta = metas[newer].startedAtMs - timeMs
            let olderDelta = timeMs - metas[older].startedAtMs
            return newerDelta <= olderDelta ? newer : older
        }
    }

    func jump(to timeMs: Int64,
              preferredCaptureKind: CaptureKind? = nil,
              visibleCaptureKinds: Set<CaptureKind>? = nil) {
        if let idx = indexNearest(to: timeMs,
                                  preferredCaptureKind: preferredCaptureKind,
                                  visibleCaptureKinds: visibleCaptureKinds) {
            selectedIndex = idx
        }
    }

    func openSnapshot(id: Int64, anchorStartedAtMs: Int64? = nil, spanMs: Int64 = 6 * 60 * 60 * 1000) {
        followLatest = false
        requestToken &+= 1
        let token = requestToken
        isLoading = true
        isLoadingOlder = false
        // Claimed up front so a live refresh arriving while this loads cannot replace the window.
        let wasAnchored = isAnchoredWindow
        isAnchoredWindow = true
        let browseQuery = currentQuery(text: "")

        let appIds = selectedAppBundleIds.isEmpty ? nil : Array(selectedAppBundleIds)
        let captureKinds = selectedCaptureKinds.isEmpty ? nil : Array(selectedCaptureKinds)
        let audioSourceKinds = selectedAudioSourceKinds.isEmpty ? nil : Array(selectedAudioSourceKinds)

        DispatchQueue.global(qos: .userInitiated).async { [weak self, spanMs, appIds, captureKinds, audioSourceKinds, wasAnchored] in
            let anchorTime: Int64?
            if let anchorStartedAtMs {
                anchorTime = anchorStartedAtMs
            } else {
                anchorTime = (try? DB.shared.snapshotMetaById(id))?.startedAtMs
            }

            guard let anchorTime else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, token == self.requestToken else { return }
                    self.isAnchoredWindow = wasAnchored
                    self.isLoading = false
                }
                return
            }

            let start = max(0, anchorTime - spanMs)
            let end = anchorTime + spanMs
            let list = (try? DB.shared.latestMetas(
                limit: 5000,
                appBundleIds: appIds,
                startMs: start,
                endMs: end,
                captureKinds: captureKinds,
                audioSourceKinds: audioSourceKinds
            )) ?? []
            let sorted = list.sorted { $0.startedAtMs > $1.startedAtMs }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard token == self.requestToken else { return }
                self.activeQuery = browseQuery
                self.isAnchoredWindow = true
                self.anchoredWindowEndMs = end
                self.hasMoreOlder = true
                self.metas = sorted
                self.selectedIndex = self.metas.firstIndex(where: { $0.id == id }) ?? (self.metas.isEmpty ? -1 : 0)
                self.refreshSegments()
                self.isLoading = false
            }
        }
    }

    func prev() {
        if selectedIndex + 1 < metas.count { selectedIndex += 1 }
        if selectedIndex >= metas.count - 2 { loadOlderIfNeeded() }
    }

    /// Fetches the next page of older rows for the active query and merges it in.
    func loadOlderIfNeeded() {
        guard hasMoreOlder, !isLoadingOlder, !isLoading, let q = activeQuery, q.supportsPaging, !metas.isEmpty else { return }
        isLoadingOlder = true
        let token = requestToken
        let oldestMs = minTimeMs
        let offset = metas.count
        DispatchQueue.global(qos: .userInitiated).async { [weak self, q] in
            // Browsing pages by time (stable under live inserts); text search pages by offset.
            let page = q.text.isEmpty
                ? q.fetch(limit: Self.pageSize, offset: 0, endMs: min(q.endMs ?? Int64.max, oldestMs))
                : q.fetch(limit: Self.pageSize, offset: offset, endMs: q.endMs)
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.requestToken else { return }
                self.isLoadingOlder = false
                let added = self.merge(page)
                self.hasMoreOlder = page.count >= Self.pageSize && added > 0
            }
        }
    }

    /// Adds rows newer than the newest loaded row without discarding older pages.
    /// Returns false when an incremental refresh does not apply and a full `load()` is needed.
    /// Live refresh while an anchored window (opened from a search result or the calendar) is shown:
    /// keep the window where it is, and re-fetch it only if new captures can still fall inside it.
    func refreshAnchoredWindow() {
        guard isAnchoredWindow, !isLoading, let selected,
              Int64(Date().timeIntervalSince1970 * 1000) <= anchoredWindowEndMs else { return }
        openSnapshot(id: selected.id, anchorStartedAtMs: selected.startedAtMs)
    }

    func refreshNewest() -> Bool {
        guard let q = activeQuery, q.text.isEmpty, !isAnchoredWindow, !isLoading, !metas.isEmpty, q == currentQuery() else {
            return false
        }
        let token = requestToken
        let newestMs = maxTimeMs
        DispatchQueue.global(qos: .userInitiated).async { [weak self, q] in
            let page = q.fetch(limit: Self.pageSize, offset: 0, endMs: q.endMs, startMs: max(q.startMs ?? 0, newestMs))
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.requestToken else { return }
                if page.count >= Self.pageSize {
                    // Too far behind to merge incrementally.
                    self.load()
                    return
                }
                self.merge(page)
                if self.followLatest, !self.metas.isEmpty { self.selectedIndex = 0 }
            }
        }
        return true
    }

    /// Merges rows into `metas`, keeping the selection on the same snapshot. Returns rows added.
    @discardableResult
    private func merge(_ rows: [SnapshotMeta]) -> Int {
        let known = Set(metas.map(\.id))
        let fresh = rows.filter { !known.contains($0.id) }
        guard !fresh.isEmpty else { return 0 }
        let selectedId = selected?.id
        metas = (metas + fresh).sorted { $0.startedAtMs > $1.startedAtMs }
        if let selectedId, let idx = metas.firstIndex(where: { $0.id == selectedId }) {
            selectedIndex = idx
        }
        refreshSegments()
        return fresh.count
    }

    private func currentQuery(text: String? = nil) -> TimelineQuery {
        let settings = SettingsStore.shared
        let trimmed = (text ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        return TimelineQuery(
            text: trimmed,
            useAI: settings.aiEmbeddingsEnabled && settings.aiModeOn && EmbeddingService.shared.dim > 0,
            fuzziness: settings.fuzziness,
            intelligentAccuracy: settings.intelligentAccuracy,
            appBundleIds: selectedAppBundleIds.isEmpty ? nil : selectedAppBundleIds.sorted(),
            captureKinds: selectedCaptureKinds.isEmpty ? nil : selectedCaptureKinds.sorted { $0.rawValue < $1.rawValue },
            audioSourceKinds: selectedAudioSourceKinds.isEmpty ? nil : selectedAudioSourceKinds.sorted { $0.rawValue < $1.rawValue },
            startMs: startMs,
            endMs: endMs
        )
    }

    func next() {
        if selectedIndex - 1 >= 0 { selectedIndex -= 1 }
    }

    func deleteSnapshot(id: Int64) {
        guard metas.contains(where: { $0.id == id }) else { return }

        requestToken &+= 1
        let token = requestToken
        isLoading = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let deletionSucceeded: Bool
            do {
                try DB.shared.deleteSnapshot(id: id)
                deletionSucceeded = true
            } catch {
                deletionSucceeded = false
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard token == self.requestToken else { return }
                self.isLoading = false

                guard deletionSucceeded else {
                    ActionFailureAlert.show("The snapshot couldn’t be deleted")
                    self.load()
                    return
                }

                self.applyDeletedSnapshotToCurrentState(id: id)
            }
        }
    }

    /// False while a text search is applied: which rows it matches can't be expressed as a filter.
    var hasDeletableRows: Bool { activeQuery?.text.isEmpty == true }

    /// Whether apps or media narrow what the timeline shows.
    var hasShownFilters: Bool {
        guard let query = activeQuery else { return false }
        return query.appBundleIds?.isEmpty == false || query.captureKinds?.isEmpty == false || query.audioSourceKinds?.isEmpty == false
    }

    /// The rows of `range` that the timeline shows, given its filters; nil if that can't be known.
    func shownRows(in range: TimelineRange) -> SnapshotRangeFilter? {
        activeQuery.flatMap { SnapshotRangeFilter(range: range, query: $0) }
    }

    /// Drops deleted rows from the window, keeping the selection on the nearest remaining snapshot.
    func removeRows(matching filter: SnapshotRangeFilter) {
        requestToken &+= 1
        isLoading = false
        isLoadingOlder = false
        let selectedId = selected?.id
        let selectedTimeMs = selected?.startedAtMs
        let matches: (SnapshotMeta) -> Bool = { $0.startedAtMs >= filter.fromMs && $0.startedAtMs < filter.toMs }
        metas.removeAll(where: matches)
        guard !metas.isEmpty else {
            selectedIndex = -1
            refreshSegments()
            load()
            return
        }
        if let selectedId, let index = metas.firstIndex(where: { $0.id == selectedId }) {
            selectedIndex = index
        } else if let selectedTimeMs {
            selectedIndex = indexNearest(to: selectedTimeMs) ?? 0
        } else {
            selectedIndex = 0
        }
        refreshSegments()
    }

    private func applyDeletedSnapshotToCurrentState(id: Int64) {
        guard let idx = metas.firstIndex(where: { $0.id == id }) else {
            load()
            return
        }

        metas.remove(at: idx)
        if metas.isEmpty {
            selectedIndex = -1
        } else {
            selectedIndex = min(idx, metas.count - 1)
        }
        refreshSegments()
    }
}

private struct TimelineSegmentKey: Hashable {
    let appBundleId: String?
    let appName: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?

    init(meta: SnapshotMeta) {
        appBundleId = meta.appBundleId
        appName = meta.appName
        captureKind = meta.captureKind
        audioSourceKind = meta.audioSourceKind
    }
}

struct TimelineSegment: Hashable {
    let appBundleId: String?
    let appName: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?
    let startMs: Int64
    let endMs: Int64
    let toleratedNonAppMs: Int64
    let actualNonAppMs: Int64
}
