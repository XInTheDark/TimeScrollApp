import SwiftUI
import AppKit

/// Searching from the timeline window: running it, going between the results and a moment on the
/// timeline, and the keys for both.
extension TimelineUnifiedView {
  var canSearchByMeaning: Bool {
    settings.aiEmbeddingsEnabled && EmbeddingService.shared.dim > 0
  }

  /// The search as the window is set now. Uses the applied query, not what is being typed.
  var searchCriteria: SearchCriteria {
    SearchCriteria(
      text: model.query,
      usesAI: canSearchByMeaning && settings.aiModeOn,
      sort: searchSort,
      appBundleIds: model.selectedAppBundleIds.isEmpty ? nil : model.selectedAppBundleIds.sorted(),
      captureKinds: model.selectedCaptureKinds.isEmpty ? nil : model.selectedCaptureKinds.sorted { $0.rawValue < $1.rawValue },
      audioSourceKinds: model.selectedAudioSourceKinds.isEmpty
        ? nil : model.selectedAudioSourceKinds.sorted { $0.rawValue < $1.rawValue },
      displayKeys: model.selectedDisplayKeys.isEmpty ? nil : model.selectedDisplayKeys.sorted(),
      startMs: model.startMs,
      endMs: model.endMs,
      fuzziness: settings.fuzziness,
      intelligentAccuracy: settings.intelligentAccuracy)
  }

  private var searchFilters: Binding<SearchFilters> {
    Binding(
      get: {
        SearchFilters(start: startDate, end: endDate, appBundleIds: model.selectedAppBundleIds,
                      captureKinds: model.selectedCaptureKinds, audioSourceKinds: model.selectedAudioSourceKinds,
                      displayKeys: model.selectedDisplayKeys)
      },
      set: { filters in
        startDate = filters.start
        endDate = filters.end
        model.startMs = filters.start.map { Int64($0.timeIntervalSince1970 * 1000) }
        model.endMs = filters.end.map { Int64($0.timeIntervalSince1970 * 1000) }
        model.selectedAppBundleIds = filters.appBundleIds
        model.selectedCaptureKinds = filters.captureKinds
        model.selectedAudioSourceKinds = filters.audioSourceKinds
        model.selectedDisplayKeys = filters.displayKeys
      })
  }

  var resultsStage: some View {
    SearchResultsView(
      model: search, filters: searchFilters, showsMedia: settings.audioFeatureEnabled,
      canUseAI: canSearchByMeaning,
      actions: SearchResultsView.Actions(
        showInTimeline: showResultInTimeline,
        close: closeSearch,
        sort: { searchSort = $0 },
        searchWithAI: { settings.aiModeOn = true },
        searchExactWords: { settings.aiModeOn = false },
        removeQuotes: { query = model.query.replacingOccurrences(of: "\"", with: ""); showResults() }))
  }

  var searchReturnBar: some View {
    SearchReturnBar(model: search, onBack: backToResults, onStep: stepResultOnTimeline, onClose: closeSearch)
  }

  var aiSearchButton: some View {
    SearchAIButton(isOn: settings.aiModeOn, isAvailable: canSearchByMeaning) { settings.aiModeOn.toggle() }
  }

  func showResults() {
    applyFilters()
    // From a result on the timeline, searching for the same again keeps the place in the list.
    let isReturning = isViewingResult && search.criteria == searchCriteria
    showingResults = true
    isViewingResult = false
    showFilters = false
    if !isReturning { search.run(searchCriteria) }
  }

  func showResultInTimeline() {
    guard let screen = search.selectedScreen else {
      if let item = search.selected?.item { SearchOpenAction.open(item) }
      return
    }
    showingResults = false
    isViewingResult = true
    model.openSnapshot(id: screen.id, anchorStartedAtMs: screen.startedAtMs)
  }

  func backToResults() {
    isViewingResult = false
    showingResults = true
    // Dates picked in the toolbar's Filters while on the timeline apply here; the typed query waits for Search.
    model.startMs = startDate.map { Int64($0.timeIntervalSince1970 * 1000) }
    model.endMs = endDate.map { Int64($0.timeIntervalSince1970 * 1000) }
    search.resume(searchCriteria)
  }

  /// A match clicked on the timeline: select it, and show it if the timeline is what is on screen.
  func openSearchMark(_ mark: TimelineSearchMarks.Mark) {
    search.select(mark.rowID)
    search.showScreen(mark.screenIndex)
    if isViewingResult { showResultInTimeline() }
  }

  /// Opens the next or previous result that has a screen.
  private func stepResultOnTimeline(by step: Int) {
    guard var position = search.selectedPosition else { return }
    repeat { position += step } while search.rows.indices.contains(position) && search.rows[position].screens.isEmpty
    guard search.rows.indices.contains(position) else {
      // Past the last result read so far: read on, so the next press has somewhere to go.
      if step > 0 { search.loadMore() }
      return
    }
    search.select(search.rows[position].id)
    showResultInTimeline()
  }

  /// Leaves search altogether and shows the timeline again.
  func closeSearch() {
    endSearch()
    query = ""
    model.query = ""
    model.load()
  }

  /// Drops the search without reloading, for when something else takes over the window.
  func endSearch() {
    showingResults = false
    isViewingResult = false
    search.clear()
  }

  /// True when the key was a search key and is used up.
  func handleSearchKey(_ event: NSEvent, in window: NSWindow) -> Bool {
    let isTyping = window.firstResponder is NSText
    if showingResults {
      // Text still being composed (an input method's candidates) takes its own Return.
      let isComposing = (window.firstResponder as? NSTextView)?.hasMarkedText() ?? false
      let showsTypedSearch = isTyping && !isComposing && search.selected != nil && search.criteria == searchCriteria
      guard let command = SearchKeyCommand.inResults(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                                     isTyping: isTyping, showsTypedSearch: showsTypedSearch) else { return false }
      // A selection in the preview's text copies itself.
      if command == .copyText, window.firstResponder is NSTextView { return false }
      if isTyping { window.makeFirstResponder(nil) }
      perform(command)
      return true
    }
    guard isViewingResult, let command = SearchKeyCommand.inTimeline(
      keyCode: event.keyCode, modifiers: event.modifierFlags, isTyping: isTyping) else { return false }
    if command == .back { backToResults() } else { stepResultOnTimeline(by: command == .nextResult ? 1 : -1) }
    return true
  }

  private func perform(_ command: SearchKeyCommand) {
    switch command {
    case .previousResult: search.moveSelection(by: -1)
    case .nextResult: search.moveSelection(by: 1)
    case .newerScreen: search.stepScreen(by: -1)
    case .olderScreen: search.stepScreen(by: 1)
    case .zoom: if search.selectedScreen?.captureKind == .screen { search.isZoomed.toggle() }
    case .activate: if search.layout == .grid { search.layout = .list } else { showResultInTimeline() }
    case .openItem: if let item = search.selected?.item { SearchOpenAction.open(item) }
    case .copyText: if let screen = search.selectedScreen { SnapshotActions.copyText(snapshotId: screen.id) }
    case .back: if search.isZoomed { search.isZoomed = false } else { closeSearch() }
    }
  }
}
