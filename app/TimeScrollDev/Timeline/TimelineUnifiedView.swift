import SwiftUI
import AppKit

struct TimelineUnifiedView: View {
    @ObservedObject var appState = AppState.shared
    @StateObject var model = TimelineModel()
    @StateObject var liveRefresh = TimelineLiveRefreshScheduler()
    @StateObject var sessionLoader = TimelineSessionLoader()
    @StateObject var warpPointLoader = TimelineWarpPointLoader()
    @AppStorage(TimeWarpSettings.showsWarpPointsKey) var showWarpPoints: Bool = true
    @AppStorage(TimeWarpSettings.enabledKey) var timeWarpEnabled: Bool = true
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject var vault = VaultManager.shared
    @AppStorage("ui.timeline.compressed") var compressedTimeline: Bool = true
    @AppStorage("ui.timeline.invertScrollDirection") var invertTimelineScrollDirection: Bool = false
    @AppStorage("ui.timeline.showScreenStrips") var showScreenTimelineStrips: Bool = true
    @AppStorage("ui.timeline.showAudioStrips") var showAudioTimelineStrips: Bool = true
    @AppStorage("ui.timeline.showSessions") var showTimelineSessions: Bool = true
    @AppStorage("ui.timeline.height") var storedTimelineHeight: Double = 116

    @State var query: String = ""
    @State var showFilters: Bool = false
    @State var startDate: Date? = nil
    @State var endDate: Date? = nil
    @State var keyMonitor: Any? = nil
    @State var hostWindow = HostingWindowReference()
    @State var showingResults: Bool = false
    /// A result is open on the timeline and the results can be returned to.
    @State var isViewingResult: Bool = false
    @State var searchSort: SearchCriteria.Sort = .best
    @StateObject var search = SearchResultsModel()
    @State var timelineResizeStartHeight: Double?
    /// Not observed here: the views that show it observe it, so a drag doesn't redo this body.
    @State var rangeSelection = TimelineRangeSelection()
    /// Not observed here either: only the menu bar shows its state.
    @State var menuActions = TimelineMenuActions()
    @FocusState var searchFieldFocused: Bool
    @State var debugOpen: Bool = false

    private let minMsPerPt = TimelineModel.minMsPerPoint
    private let maxMsPerPt = TimelineModel.maxMsPerPoint

    var activeFilterCount: Int {
        (model.startMs != nil ? 1 : 0)
        + (model.endMs != nil ? 1 : 0)
        + (model.selectedAppBundleIds.isEmpty ? 0 : 1)
        + (model.selectedCaptureKinds.isEmpty ? 0 : 1)
        + (model.selectedAudioSourceKinds.isEmpty ? 0 : 1)
        + (model.selectedDisplayKeys.isEmpty ? 0 : 1)
    }

    var visibleTimelineCaptureKinds: Set<CaptureKind> {
        var visible: Set<CaptureKind> = []
        if showScreenTimelineStrips {
            visible.insert(.screen)
        }
        if settings.audioFeatureEnabled && showAudioTimelineStrips {
            visible.insert(.audio)
        }
        return visible.isEmpty ? [.screen] : visible
    }

    private var menuAvailability: TimelineMenuAvailability {
        TimelineMenuAvailability(selectedKind: model.selected?.captureKind,
                                 isShowingResults: showingResults,
                                 isLocked: settings.vaultEnabled && !vault.isUnlocked)
    }

    var bottomTimelineHeight: CGFloat {
        CGFloat(clampedTimelineHeight)
    }

    var clampedTimelineHeight: Double {
        min(280, max(92, storedTimelineHeight))
    }

    var timelineCanvasHeight: CGFloat {
        max(72, bottomTimelineHeight - 14)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                centerStage
                RangeSummaryPanelSlot(selection: rangeSelection, isTimelineFiltered: { model.hasShownFilters })
            }
            RangeSelectionBarSlot(selection: rangeSelection, timeline: model, onSearch: searchInRange)
            Divider()
            bottomTimeline
        }
        .onAppear {
            _ = SnapshotStore.shared.snapshotsDir
            model.load()
            installKeyMonitor()
            // Keep the text field in sync with the applied model query
            query = model.query
            // Clamp any previously persisted msPerPoint into the new, saner range
            model.msPerPoint = min(max(model.msPerPoint, minMsPerPt), maxMsPerPt)
        }
        .onDisappear { removeKeyMonitor() }
        .focusedSceneObject(menuActions)
        .onChange(of: menuAvailability, initial: true) { _, availability in
            menuActions.availability = availability
        }
        .onReceive(menuActions.commands) { command in
            switch command {
            case .toggleSelection: rangeSelection.toggle()
            case .timeWarpToMoment:
                if let timeMs = model.selected?.startedAtMs { TimeWarpWindowController.shared.present(momentMs: timeMs) }
            default: break
            }
        }
        .onReceive(rangeSelection.$isActive.removeDuplicates()) { isActive in
            menuActions.isSelecting = isActive
        }
        .background(HostingWindowReader(reference: hostWindow).frame(width: 0, height: 0))
        #if DEBUG
        .background {
            if DemoMode.isActive {
                DemoSceneAnchor(timeline: model, selection: rangeSelection) { text in
                    query = text
                    DispatchQueue.main.async { showResults() }
                }
            }
        }
        #endif
        .onChange(of: vault.isUnlocked) { _, unlocked in
            // When the vault gets unlocked, reload timeline and show a loading state
            if unlocked {
                model.load()
            } else {
                rangeSelection.end()
                endSearch()
                // Turning encryption off also ends the unlocked state; that is not a lock and
                // reloads below, so clear history only while the vault is still on.
                if vault.isVaultEnabled {
                    model.clearForVaultLock()
                    sessionLoader.clear()
                    warpPointLoader.clear()
                }
            }
        }
        .onChange(of: vault.isVaultEnabled) { _, enabled in
            // Encryption turned off: the database is readable as plaintext now.
            if !enabled { model.load() }
        }
        .onChange(of: appState.lastSnapshotTick) { _, _ in
            liveRefresh.notify()
        }
        .background(TimelineRefreshObserver(scheduler: liveRefresh,
            refresh: { reloadTimelineKeepingSelection() },
            isReady: { !model.isLoading },
            isEnabled: { settings.refreshOnNewSnapshot && (!settings.vaultEnabled || vault.isUnlocked) })
            .frame(width: 0, height: 0))
        // If the user clears the search field, automatically return to timeline
        .onChange(of: query) { _, newVal in
            let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
            // Only a typed query: an empty search lists the latest screens and stays.
            if trimmed.isEmpty && !model.query.isEmpty && (showingResults || isViewingResult) {
                closeSearch()
            }
        }
        // Filters, AI, sort or search settings changed with the results open.
        .onChange(of: searchCriteria) { _, criteria in
            if showingResults, criteria != search.criteria { search.run(criteria) }
        }
        // Keep text field reflecting the currently applied model query (e.g. after programmatic changes)
        .onChange(of: model.query) { _, newVal in
            if query != newVal { query = newVal }
        }
        .onChange(of: showFilters) { _, open in
            guard !open, !showingResults else { return }
            // Only the filters: text still being typed is applied by searching, and a window
            // opened on a moment stays where it is unless a filter really changed.
            applyFilterDates()
            if model.hasUnappliedFilters { model.load() }
        }
        .onChange(of: showScreenTimelineStrips) { _, _ in
            ensureSelectionMatchesVisibleTimelineTracks()
        }
        .onChange(of: showAudioTimelineStrips) { _, _ in
            ensureSelectionMatchesVisibleTimelineTracks()
        }
        .onChange(of: settings.audioFeatureEnabled) { _, _ in
            ensureSelectionMatchesVisibleTimelineTracks()
        }
        .onChange(of: model.dataRevision, initial: true) { _, _ in
            refreshSessions()
            refreshWarpPoints()
        }
        .onChange(of: showsWarpPoints) { _, _ in refreshWarpPoints() }
        .onReceive(TimelineJumpRequest.shared.$pending.compactMap { $0 }) { snapshot in
            TimelineJumpRequest.shared.pending = nil
            endSearch()
            model.openSnapshot(id: snapshot.id, anchorStartedAtMs: snapshot.startedAtMs)
        }
        .onReceive(NotificationCenter.default.publisher(for: TimeWarpSettings.warpPointsChangedNotification)) { _ in refreshWarpPoints() }
        // Loaded rows still carry the display key their history had before it was adopted.
        .onReceive(NotificationCenter.default.publisher(for: DB.displayKeysAdoptedNotification)) { note in
            model.reloadForChangedDisplayKeys(DB.adoptedDisplayKeys(in: note))
        }
        .onChange(of: showTimelineSessions) { _, _ in refreshSessions() }
        .onChange(of: settings.sessionSensitivity) { _, _ in refreshSessions() }
        .onChange(of: vault.isUnlocked) { _, _ in
            refreshSessions()
            refreshWarpPoints()
        }
        .frame(minWidth: 1000, minHeight: 700)
    }

    var showsWarpPoints: Bool { timeWarpEnabled && showWarpPoints }

    /// Warp points for the loaded range, read from a small index.
    private func refreshWarpPoints() {
        warpPointLoader.refresh(fromMs: model.minTimeMs, toMs: model.maxTimeMs + 1, enabled: showsWarpPoints)
    }

    /// Sessions for the loaded range; the provider serves unchanged days from its cache.
    private func refreshSessions() {
        sessionLoader.refresh(fromMs: model.minTimeMs, toMs: model.maxTimeMs + 1,
                              sensitivity: settings.sessionSensitivity, enabled: showTimelineSessions)
    }

    @MainActor
    private func reloadTimelineKeepingSelection() {
        if model.isAnchoredWindow, !showingResults {
            model.refreshAnchoredWindow()
            return
        }

        if !model.refreshNewest() {
            model.load()
        }
        if model.followLatest {
            model.jumpToEndToken &+= 1
        }
    }

    func applyFilters() {
        model.query = query
        applyFilterDates()
    }

    private func applyFilterDates() {
        model.startMs = startDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        model.endMs = endDate.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    func searchAndJump() {
        applyFilters()
        model.load()
        endSearch()
        showFilters = false
    }

    /// Applies the range as the search's dates and leaves the rest of the search to the user.
    private func searchInRange(_ range: TimelineRange) {
        startDate = Date(timeIntervalSince1970: TimeInterval(range.fromMs) / 1000)
        endDate = Date(timeIntervalSince1970: TimeInterval(range.toMs - 1) / 1000)
        rangeSelection.end()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            applyFilters()
            searchFieldFocused = true
        } else {
            showResults()
        }
    }

    func jumpToEnd() {
        if model.isAnchoredWindow { model.load() }
        if !model.metas.isEmpty { model.selectedIndex = 0 }
        model.jumpToEndToken &+= 1
    }

    private func ensureSelectionMatchesVisibleTimelineTracks() {
        guard let selected = model.selected else { return }
        let visibleKinds = visibleTimelineCaptureKinds
        guard !visibleKinds.contains(selected.captureKind) else { return }
        model.jump(to: selected.startedAtMs, visibleCaptureKinds: visibleKinds)
    }
}
