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
    @Published var selectedDisplayKeys: Set<String> = []
    @Published var startMs: Int64? = nil
    @Published var endMs: Int64? = nil

    // Data
    @Published private(set) var metas: [SnapshotMeta] = [] { // DESC by time
        didSet {
            dataRevision &+= 1
            rebuildDisplayIndex()
        }
    }
    private(set) var dataRevision: UInt64 = 0
    @Published private(set) var knownDisplays: [DisplayInfo] = [] {
        didSet { rebuildDisplayIndex() }
    }
    private(set) var topologyIntervals: [DisplayTopologyInterval] = []
    private(set) var carryInFramesByDisplayKey: [String: SnapshotMeta] = [:]
    private(set) var displayIndex: DisplayTimelineIndex = .empty
    @Published var isAllDisplaysMode: Bool = false
    @Published private(set) var focusedDisplayKey: String? = nil
    private var cachedActiveFramesKey: (revision: UInt64, selectedIndex: Int)?
    private var cachedActiveFrames: [ResolvedDisplayFrame] = []

    @Published private(set) var segments: [TimelineSegment] = [] // chronological
    @Published private(set) var displayLanes: [TimelineDisplayLane] = []
    private(set) var segmentsRevision: UInt64 = 0
    @Published var selectedIndex: Int = -1 {
        didSet {
            if selectedIndex != oldValue,
               metas.indices.contains(selectedIndex),
               metas[selectedIndex].captureKind == .screen,
               let key = metas[selectedIndex].displayKey {
                if focusedDisplayKey == nil {
                    focusedDisplayKey = key
                }
            }
        }
    }
    @Published var jumpToEndToken: Int = 0

    // Zoom + UI state
    @AppStorage("ui.timeline.msPerPoint") var msPerPoint: Double = 60_000
    @AppStorage("ui.timeline.followLatest") var followLatest: Bool = false
    @AppStorage("ui.overlay.offsetX") var overlayOffsetX: Double = 0
    @AppStorage("ui.overlay.offsetY") var overlayOffsetY: Double = 220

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

    var displayViewMode: DisplayViewMode {
        if isAllDisplaysMode { return .all }
        if let key = focusedDisplayKey ?? selected?.displayKey {
            return .single(key)
        }
        return .single("")
    }

    var activeDisplayFrames: [ResolvedDisplayFrame] {
        guard let selected, selected.captureKind == .screen else { return [] }
        let cacheKey = (revision: dataRevision, selectedIndex: selectedIndex)
        if let cached = cachedActiveFramesKey, cached == cacheKey {
            return cachedActiveFrames
        }
        let frames = displayIndex.activeFrames(at: selected.startedAtMs,
                                               selectedIndex: selectedIndex,
                                               metas: metas)
        cachedActiveFramesKey = cacheKey
        cachedActiveFrames = frames
        return frames
    }

    /// True too when the next older frame is not loaded yet: with one of several displays shown,
    /// its older frames can lie beyond the loaded rows while other displays' rows still follow.
    var canStepOlder: Bool {
        displayIndex.stepIndex(from: selectedIndex, older: true, mode: displayViewMode, metas: metas) != nil
            || (hasMoreOlder && metas.indices.contains(selectedIndex))
    }

    var canStepNewer: Bool {
        displayIndex.stepIndex(from: selectedIndex, older: false, mode: displayViewMode, metas: metas) != nil
    }

    func displayLabel(for key: String?) -> String? {
        displayIndex.displayLabel(for: key)
    }

    func selectDisplay(_ key: String) {
        let wasAll = isAllDisplaysMode
        let previousFocus = focusedDisplayKey
        isAllDisplaysMode = false
        focusedDisplayKey = key
        if let currentTime = selected?.startedAtMs {
            if let idx = displayIndex.indexForDisplay(key, at: currentTime, metas: metas) {
                selectedIndex = idx
            } else if let carryIn = displayIndex.carryInFrame(for: key, at: currentTime) {
                openSnapshot(id: carryIn.id, anchorStartedAtMs: carryIn.startedAtMs)
                return
            }
        }
        if wasAll || previousFocus != key {
            refreshSegments()
        }
    }

    func selectDisplay(shortcutNumber: Int) {
        guard let frame = activeDisplayFrames.first(where: { $0.shortcutNumber == shortcutNumber }) else { return }
        selectDisplay(frame.display.key)
    }

    func setAllDisplaysMode(_ enabled: Bool) {
        guard isAllDisplaysMode != enabled else { return }
        isAllDisplaysMode = enabled
        refreshSegments()
    }

    func toggleAllDisplaysMode() {
        setAllDisplaysMode(!isAllDisplaysMode)
    }

    private func rebuildDisplayIndex() {
        displayIndex = DisplayTimelineIndex(metas: metas,
                                            knownDisplays: knownDisplays,
                                            topologyIntervals: topologyIntervals,
                                            carryInFramesByDisplayKey: carryInFramesByDisplayKey)
        cachedActiveFramesKey = nil
        cachedActiveFrames = []
    }

    nonisolated private static func fetchDisplayContext(
        for sortedDesc: [SnapshotMeta],
        displays: [DisplayInfo],
        query: TimelineQuery
    ) -> (topologies: [DisplayTopologyInterval], carryIns: [String: SnapshotMeta]) {
        guard let oldestMs = sortedDesc.last?.startedAtMs,
              let newestMs = sortedDesc.first?.startedAtMs else {
            return ([], [:])
        }
        let jitter = DisplayTimelineIndex.startupJitterMs
        let topologies = (try? DB.shared.displayTopologyIntervals(fromMs: oldestMs - jitter,
                                                                  toMs: newestMs + jitter)) ?? []
        let allowsScreen = query.captureKinds == nil || query.captureKinds?.contains(.screen) == true
        guard query.text.isEmpty, allowsScreen else {
            return (topologies, [:])
        }

        let topologyAtOldest = topologies.last(where: { $0.contains(oldestMs, toleranceMs: 0) })
            ?? topologies.last(where: { $0.contains(oldestMs, toleranceMs: jitter) })
        let filterKeys = query.displayKeys.map(Set.init)
        var candidateKeys: Set<String>
        if let topologyAtOldest {
            candidateKeys = topologyAtOldest.displayKeys
        } else {
            candidateKeys = Set(displays.map(\.key))
        }
        if let filterKeys {
            candidateKeys = candidateKeys.intersection(filterKeys)
        }
        guard candidateKeys.count > 1 else {
            return (topologies, [:])
        }

        var floors: [String: Int64] = [:]
        for key in candidateKeys {
            let baseFloor: Int64
            if let topologyAtOldest, topologyAtOldest.displayKeys.contains(key) {
                baseFloor = topologyAtOldest.startedAtMs - jitter
            } else {
                baseFloor = oldestMs - DisplayTimelineIndex.captureBreakMs
            }
            floors[key] = max(query.startMs ?? 0, baseFloor)
        }
        let carryIns = (try? DB.shared.carryInScreenMetas(beforeMs: oldestMs,
                                                          floorByDisplayKey: floors,
                                                          appBundleIds: query.appBundleIds)) ?? [:]
        return (topologies, carryIns)
    }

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
            let displays = (try? DB.shared.allDisplays()) ?? []
            let sorted = list.sorted { $0.startedAtMs > $1.startedAtMs }
            let displayContext = Self.fetchDisplayContext(for: sorted, displays: displays, query: q)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard token == self.requestToken else { return }
                self.activeQuery = q
                self.isAnchoredWindow = false
                self.hasMoreOlder = q.supportsPaging && list.count >= limit
                self.topologyIntervals = displayContext.topologies
                self.carryInFramesByDisplayKey = displayContext.carryIns
                self.knownDisplays = displays
                self.metas = sorted
                if self.followLatest {
                    self.selectedIndex = self.metas.isEmpty ? -1 : 0
                } else if let prev = previousSelectedId,
                          let idx = self.metas.firstIndex(where: { $0.id == prev }) {
                    self.selectedIndex = idx
                } else {
                    self.selectedIndex = self.metas.isEmpty ? -1 : 0
                }
                if self.focusedDisplayKey == nil {
                    self.focusedDisplayKey = self.selected?.displayKey
                } else if let focused = self.focusedDisplayKey,
                          self.displayIndex.indicesByDisplayKey[focused] == nil {
                    self.focusedDisplayKey = self.selected?.displayKey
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
        knownDisplays = []
        topologyIntervals = []
        carryInFramesByDisplayKey = [:]
        metas = []
        segments = []
        displayLanes = []
        segmentsRevision &+= 1
        selectedIndex = -1
        focusedDisplayKey = nil
        isAllDisplaysMode = false
        playbackTimeMs = nil
        isLoading = false
    }

    func refreshSegments() {
        // Build locally and publish once; appending to the @Published array would notify
        // observers for every segment.
        var segments: [TimelineSegment] = []
        var lanes: [TimelineDisplayLane] = []
        defer {
            self.segments = segments
            self.displayLanes = lanes
            self.segmentsRevision &+= 1
        }
        guard !metas.isEmpty else { return }

        if isAllDisplaysMode && displayIndex.hasMultipleDisplays {
            lanes = TimelineDisplayLanePlanner.buildLanes(metas: metas,
                                                          displayIndex: displayIndex,
                                                          resolvedEndMs: resolvedEndMs(for:))
        }

        let filterDisplayKey: String? = (!isAllDisplaysMode && displayIndex.hasMultipleDisplays)
            ? (focusedDisplayKey ?? selected?.displayKey)
            : nil
        let sourceMetas: [SnapshotMeta]
        if let filterDisplayKey {
            sourceMetas = metas.filter { meta in
                meta.captureKind != .screen || meta.displayKey == nil || meta.displayKey == filterDisplayKey
            }
        } else {
            sourceMetas = metas
        }
        guard !sourceMetas.isEmpty else { return }

        let asc = sourceMetas.sorted { $0.startedAtMs < $1.startedAtMs }
        segments = TimelineDisplayLanePlanner.buildSegments(from: asc, resolvedEndMs: resolvedEndMs(for:))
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

        if preferredCaptureKind == .screen || (preferredCaptureKind == nil && allowedKinds.contains(.screen)),
           !isAllDisplaysMode,
           displayIndex.hasMultipleDisplays,
           let focusKey = focusedDisplayKey ?? selected?.displayKey,
           let idx = displayIndex.nearestIndexForDisplay(focusKey,
                                                         to: timeMs,
                                                         startedAtRange: startedAtRange,
                                                         metas: metas),
           scope(metas[idx]) {
            return idx
        }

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
              preferredDisplayKey: String? = nil,
              visibleCaptureKinds: Set<CaptureKind>? = nil) {
        if let preferredDisplayKey,
           preferredCaptureKind == .screen || preferredCaptureKind == nil {
            if let idx = displayIndex.nearestIndexForDisplay(preferredDisplayKey, to: timeMs, metas: metas) {
                selectedIndex = idx
                if focusedDisplayKey != preferredDisplayKey {
                    focusedDisplayKey = preferredDisplayKey
                    if !isAllDisplaysMode { refreshSegments() }
                }
                return
            }
        }
        if let idx = indexNearest(to: timeMs,
                                  preferredCaptureKind: preferredCaptureKind,
                                  visibleCaptureKinds: visibleCaptureKinds) {
            selectedIndex = idx
            if !isAllDisplaysMode,
               metas[idx].captureKind == .screen,
               let key = metas[idx].displayKey,
               focusedDisplayKey != key {
                focusedDisplayKey = key
                refreshSegments()
            }
        }
    }

    /// `keepsDisplayMode` is for reading the same window again: the display or All mode the user
    /// is in stays, where opening a snapshot focuses the display it was captured on.
    func openSnapshot(id: Int64, anchorStartedAtMs: Int64? = nil, spanMs: Int64 = 6 * 60 * 60 * 1000,
                      keepsDisplayMode: Bool = false) {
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
        let displayKeys = selectedDisplayKeys.isEmpty ? nil : Array(selectedDisplayKeys)

        DispatchQueue.global(qos: .userInitiated).async { [weak self, spanMs, appIds, captureKinds, audioSourceKinds, displayKeys, wasAnchored] in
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
                audioSourceKinds: audioSourceKinds,
                displayKeys: displayKeys
            )) ?? []
            let displays = (try? DB.shared.allDisplays()) ?? []
            let sorted = list.sorted { $0.startedAtMs > $1.startedAtMs }
            let displayContext = Self.fetchDisplayContext(for: sorted, displays: displays, query: browseQuery)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard token == self.requestToken else { return }
                self.activeQuery = browseQuery
                self.isAnchoredWindow = true
                self.anchoredWindowEndMs = end
                self.hasMoreOlder = true
                self.topologyIntervals = displayContext.topologies
                self.carryInFramesByDisplayKey = displayContext.carryIns
                self.knownDisplays = displays
                self.metas = sorted
                self.selectedIndex = self.metas.firstIndex(where: { $0.id == id }) ?? (self.metas.isEmpty ? -1 : 0)
                if !keepsDisplayMode, let openedDisplay = self.selected?.displayKey {
                    self.isAllDisplaysMode = false
                    self.focusedDisplayKey = openedDisplay
                } else if let focused = self.focusedDisplayKey,
                          self.displayIndex.indicesByDisplayKey[focused] == nil {
                    // The focused display has nothing in this window any more.
                    self.focusedDisplayKey = self.selected?.displayKey
                }
                self.refreshSegments()
                self.isLoading = false
            }
        }
    }

    func prev() {
        if let nextIndex = displayIndex.stepIndex(from: selectedIndex,
                                                  older: true,
                                                  mode: displayViewMode,
                                                  metas: metas) {
            selectedIndex = nextIndex
            if !isAllDisplaysMode,
               metas[nextIndex].captureKind == .screen,
               let key = metas[nextIndex].displayKey,
               focusedDisplayKey != key {
                focusedDisplayKey = key
                refreshSegments()
            }
        } else {
            // Nothing older is loaded for what is being shown; it may be further back.
            loadOlderIfNeeded()
        }
        if selectedIndex >= metas.count - 4 { loadOlderIfNeeded() }
    }

    /// Fetches the next page of older rows for the active query and merges it in.
    func loadOlderIfNeeded() {
        guard hasMoreOlder, !isLoadingOlder, !isLoading, let q = activeQuery, q.supportsPaging, !metas.isEmpty else { return }
        isLoadingOlder = true
        let token = requestToken
        let oldestMs = minTimeMs
        let newestMs = maxTimeMs
        let offset = metas.count
        let displaysSnapshot = knownDisplays
        DispatchQueue.global(qos: .userInitiated).async { [weak self, q] in
            // Browsing pages by time (stable under live inserts); text search pages by offset.
            let page = q.text.isEmpty
                ? q.fetch(limit: Self.pageSize, offset: 0, endMs: min(q.endMs ?? Int64.max, oldestMs))
                : q.fetch(limit: Self.pageSize, offset: offset, endMs: q.endMs)
            let newOldestMs = page.map(\.startedAtMs).min() ?? oldestMs
            let boundaryStubs = [
                SnapshotMeta(id: -1, startedAtMs: newestMs, endedAtMs: nil, path: "", appBundleId: nil, appName: nil, thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil),
                SnapshotMeta(id: -2, startedAtMs: newOldestMs, endedAtMs: nil, path: "", appBundleId: nil, appName: nil, thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil)
            ]
            let displayContext = Self.fetchDisplayContext(for: boundaryStubs, displays: displaysSnapshot, query: q)
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.requestToken else { return }
                self.isLoadingOlder = false
                self.topologyIntervals = displayContext.topologies
                self.carryInFramesByDisplayKey = displayContext.carryIns
                let added = self.merge(page)
                if added == 0 { self.rebuildDisplayIndex() }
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
        openSnapshot(id: selected.id, anchorStartedAtMs: selected.startedAtMs, keepsDisplayMode: true)
    }

    /// History was filed under another display key (see `DB.adoptLegacyDisplayKeys`). The filter
    /// and focus follow their display to its new key, and the loaded window is read again where
    /// it is, since its rows still carry the old one.
    func reloadForChangedDisplayKeys(_ newKeyByOldKey: [String: String]) {
        if !selectedDisplayKeys.isDisjoint(with: newKeyByOldKey.keys) {
            selectedDisplayKeys = Set(selectedDisplayKeys.map { newKeyByOldKey[$0] ?? $0 })
        }
        if let focused = focusedDisplayKey, let key = newKeyByOldKey[focused] {
            focusedDisplayKey = key
        }
        // Nothing loaded and nothing loading: the first load reads the new keys anyway.
        guard activeQuery != nil || isLoading else { return }
        if isAnchoredWindow, let selected {
            openSnapshot(id: selected.id, anchorStartedAtMs: selected.startedAtMs, keepsDisplayMode: true)
        } else {
            load()
        }
    }

    func refreshNewest() -> Bool {
        guard let q = activeQuery, q.text.isEmpty, !isAnchoredWindow, !isLoading, !metas.isEmpty, q == currentQuery() else {
            return false
        }
        let token = requestToken
        let newestMs = maxTimeMs
        let oldestMs = minTimeMs
        DispatchQueue.global(qos: .userInitiated).async { [weak self, q] in
            let page = q.fetch(limit: Self.pageSize, offset: 0, endMs: q.endMs, startMs: max(q.startMs ?? 0, newestMs))
            let displays = (try? DB.shared.allDisplays()) ?? []
            let latestMs = max(newestMs, page.map(\.startedAtMs).max() ?? newestMs)
            let jitter = DisplayTimelineIndex.startupJitterMs
            let topologies = (try? DB.shared.displayTopologyIntervals(fromMs: oldestMs - jitter,
                                                                      toMs: latestMs + jitter)) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.requestToken else { return }
                if page.count >= Self.pageSize {
                    // Too far behind to merge incrementally.
                    self.load()
                    return
                }
                var indexNeedsRebuild = false
                if topologies != self.topologyIntervals {
                    self.topologyIntervals = topologies
                    indexNeedsRebuild = true
                }
                if displays != self.knownDisplays {
                    self.knownDisplays = displays
                    indexNeedsRebuild = false // didSet rebuilt it
                }
                let added = self.merge(page)
                if added == 0 && indexNeedsRebuild {
                    self.rebuildDisplayIndex()
                }
                if self.followLatest, !self.metas.isEmpty {
                    if !self.isAllDisplaysMode,
                       let focusKey = self.focusedDisplayKey,
                       let latestForFocus = self.displayIndex.indicesByDisplayKey[focusKey]?.first {
                        self.selectedIndex = latestForFocus
                    } else {
                        self.selectedIndex = 0
                    }
                }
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

    /// Whether the dates, apps, media or displays chosen now differ from the ones the loaded
    /// window was read with. The search text is left out: it is applied by searching.
    var hasUnappliedFilters: Bool {
        guard let loaded = activeQuery else { return false }
        return currentQuery(text: loaded.text) != loaded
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
            endMs: endMs,
            displayKeys: selectedDisplayKeys.isEmpty ? nil : selectedDisplayKeys.sorted()
        )
    }

    func next() {
        if let nextIndex = displayIndex.stepIndex(from: selectedIndex,
                                                  older: false,
                                                  mode: displayViewMode,
                                                  metas: metas) {
            selectedIndex = nextIndex
            if !isAllDisplaysMode,
               metas[nextIndex].captureKind == .screen,
               let key = metas[nextIndex].displayKey,
               focusedDisplayKey != key {
                focusedDisplayKey = key
                refreshSegments()
            }
        }
    }

    func deleteSnapshot(id: Int64) {
        // A display that hasn't changed since before the loaded window shows a frame that is not
        // among the loaded rows; it is deleted like any other, and the window is read again.
        guard metas.contains(where: { $0.id == id })
                || carryInFramesByDisplayKey.values.contains(where: { $0.id == id }) else { return }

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
        return query.appBundleIds?.isEmpty == false || query.captureKinds?.isEmpty == false || query.audioSourceKinds?.isEmpty == false || query.displayKeys?.isEmpty == false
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

        let deleted = metas[idx]
        let selectedId = selected?.id
        let keepsToDisplay = !isAllDisplaysMode && displayIndex.hasMultipleDisplays
        metas.remove(at: idx)
        selectedIndex = TimelineDeletionSelection.index(afterDeleting: deleted, at: idx, selectedId: selectedId,
                                                        remaining: metas, keepsToDisplay: keepsToDisplay)
        refreshSegments()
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
