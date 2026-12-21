import Foundation

/// What a search found and where the user is in it. It outlives the results view, so going to the
/// timeline and back keeps the list, the selection and the screen being looked at.
@MainActor
final class SearchResultsModel: ObservableObject {
  enum Layout: String { case list, grid }

  @Published private(set) var rows: [SearchRow] = []
  @Published private(set) var criteria: SearchCriteria?
  /// Where the results fall on the timeline.
  private(set) var timelineMarks: [TimelineSearchMarks.Mark] = []
  private(set) var timelineMarksRevision: UInt64 = 0
  @Published private(set) var isLoading = false
  @Published private(set) var isExhausted = true
  @Published private(set) var selectedID: String?
  /// Index into the selected row's screens, newest first.
  @Published private(set) var screenIndex = 0
  @Published var isZoomed = false
  /// Rows whose matches are listed under them.
  @Published private(set) var expandedIDs: Set<String> = []
  @Published var layout = SearchResultsModel.storedLayout {
    didSet { UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutKey) }
  }
  /// Results per app, from the last search that wasn't narrowed to one.
  @Published private(set) var appCounts: [SearchAppCount] = []
  /// Matches containing the typed words, when AI ranked something else first.
  @Published private(set) var exactWordCount: String?
  /// Matches hidden by the filters, when they hid everything.
  @Published private(set) var countWithoutFilters: String?
  /// Display labels keyed by `displayKey`, populated only when history spans multiple displays.
  @Published private(set) var displayLabelsByKey: [String: String] = [:]

  /// Screens read before pausing until the list is scrolled to its end.
  static let screensPerStep = 1_024
  static let layoutKey = "settings.searchViewMode"

  private let makeLoader: @Sendable (SearchCriteria) -> SearchResultsLoader
  private var loader: SearchResultsLoader?
  private var task: Task<Void, Never>?
  private var generation = 0
  private var processed = 0
  private var hasChosen = false
  private var countedText: String?

  init(makeLoader: @escaping @Sendable (SearchCriteria) -> SearchResultsLoader = { SearchResultsLoader.live($0) }) {
    self.makeLoader = makeLoader
  }

  private static var storedLayout: Layout {
    // Earlier versions stored "tiles".
    UserDefaults.standard.string(forKey: layoutKey).map { $0 == "list" ? .list : .grid } ?? .list
  }

  var selected: SearchRow? { rows.first { $0.id == selectedID } }
  var selectedPosition: Int? { rows.firstIndex { $0.id == selectedID } }
  var selectedScreen: SnapshotMeta? {
    guard let screens = selected?.screens, screens.indices.contains(screenIndex) else { return nil }
    return screens[screenIndex]
  }

  func displayLabel(for screen: SnapshotMeta?) -> String? {
    guard displayLabelsByKey.count > 1,
          let screen,
          screen.captureKind == .screen,
          let key = screen.displayKey else { return nil }
    return displayLabelsByKey[key]
  }

  /// Starts a search. The previous results stay until the first new ones arrive.
  func run(_ criteria: SearchCriteria) {
    task?.cancel()
    generation &+= 1
    if criteria.trimmed != countedText { appCounts = [] }
    self.criteria = criteria
    loader = makeLoader(criteria)
    processed = 0
    hasChosen = false
    expandedIDs = []
    isExhausted = false
    exactWordCount = nil
    countWithoutFilters = nil
    refreshDisplayLabels()
    start(replacing: true)
  }

  private func refreshDisplayLabels() {
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let displays = (try? DB.shared.allDisplays()) ?? []
      let labels = displays.count > 1 ? DisplayInfo.labels(for: displays) : [:]
      DispatchQueue.main.async { [weak self] in
        guard let self, self.displayLabelsByKey != labels else { return }
        self.displayLabelsByKey = labels
      }
    }
  }

  /// Back to results that were left showing. The same search keeps its list and selection; one
  /// whose filters, AI or order changed meanwhile is run again, so the list matches the header.
  func resume(_ criteria: SearchCriteria) {
    if criteria != self.criteria { run(criteria) }
  }

  func loadMore() {
    guard !isLoading, !isExhausted, loader != nil else { return }
    start(replacing: false)
  }

  func clear() {
    task?.cancel()
    generation &+= 1
    loader = nil
    criteria = nil
    rows = []
    appCounts = []
    countedText = nil
    setMarks([])
    selectedID = nil
    screenIndex = 0
    isZoomed = false
    expandedIDs = []
    isLoading = false
    isExhausted = true
    exactWordCount = nil
    countWithoutFilters = nil
  }

  private func start(replacing: Bool) {
    guard let loader else { return }
    isLoading = true
    let generation = generation
    let target = processed + Self.screensPerStep
    task = Task { [weak self] in
      var first = replacing
      repeat {
        let page = await loader.nextChunk()
        guard let self, generation == self.generation else { return }
        self.apply(page, isFirst: first)
        first = false
        if page.isExhausted || page.processed >= target { break }
      } while !Task.isCancelled
      await self?.finish(generation)
    }
  }

  private func apply(_ page: SearchResultsLoader.Page, isFirst: Bool) {
    // A chunk that adds nothing yet must not blank the previous results.
    if isFirst, page.rows.isEmpty, !page.isExhausted { return }
    // The latest screens would mark the whole timeline.
    setMarks(criteria?.trimmed.isEmpty == false ? TimelineSearchMarks.marks(of: page.rows) : [])
    let looking = selectedScreen?.id
    rows = page.rows
    processed = page.processed
    isExhausted = page.isExhausted
    // Until the user picks one, the first result is the selection.
    if !hasChosen || selected == nil {
      choose(rows.first)
    } else if let index = selected?.screens.firstIndex(where: { $0.id == looking }) {
      screenIndex = index
    }
    guard let criteria, criteria.appBundleIds == nil else { return }
    countedText = criteria.trimmed
    appCounts = SearchAppCount.counts(of: rows)
  }

  private func setMarks(_ marks: [TimelineSearchMarks.Mark]) {
    guard marks != timelineMarks else { return }
    timelineMarks = marks
    timelineMarksRevision &+= 1
  }

  private func finish(_ generation: Int) async {
    guard generation == self.generation, let criteria else { return }
    // The extra counts are read before loading ends, so the screen changes once.
    defer { if generation == self.generation { isLoading = false } }
    if isExhausted, rows.isEmpty { choose(nil) }
    if criteria.ranksByMeaning, criteria.sort == .best, rows.first.map({ $0.line?.hasEveryWord != true }) == true {
      var words = criteria
      words.usesAI = false
      let count = await count(words)
      if generation == self.generation { exactWordCount = count }
    }
    if rows.isEmpty, criteria.isFiltered {
      let count = await count(criteria.withoutFilters)
      if generation == self.generation { countWithoutFilters = count }
    }
  }

  /// How many results a search has, from its first screens: "3", or "20+" when there are more.
  private func count(_ criteria: SearchCriteria) async -> String? {
    let page = await makeLoader(criteria).nextChunk()
    guard !page.rows.isEmpty else { return nil }
    return page.isExhausted ? "\(page.rows.count)" : "\(page.rows.count)+"
  }

  private func choose(_ row: SearchRow?) {
    guard row?.id != selectedID else {
      screenIndex = row?.startIndex ?? 0
      return
    }
    selectedID = row?.id
    screenIndex = row?.startIndex ?? 0
    isZoomed = false
  }

  func select(_ id: String) {
    guard let row = rows.first(where: { $0.id == id }) else { return }
    hasChosen = true
    if id != selectedID { choose(row) }
    if let position = selectedPosition, position >= rows.count - 5 { loadMore() }
  }

  /// The next or previous result. Where a result's matches are listed, they are gone through first.
  func moveSelection(by step: Int) {
    guard !rows.isEmpty else { return }
    if let row = selected, let listed = listedMatches(of: row), let current = selectedMatchID,
       let index = listed.firstIndex(where: { $0.id == current }), listed.indices.contains(index + step) {
      return showMatch(listed[index + step].id, of: row.id)
    }
    let position = min(max(0, (selectedPosition ?? -1) + step), rows.count - 1)
    let row = rows[position]
    let isAnother = row.id != selectedID
    // Also at the last result, where selecting it again is what loads more.
    select(row.id)
    // Entered from below, a list of matches is gone through from its end.
    if isAnother, let listed = listedMatches(of: row), let match = step < 0 ? listed.last : listed.first {
      showMatch(match.id, of: row.id)
    }
  }

  /// The match the screen being looked at belongs to; nil for a screen without the words.
  var selectedMatchID: Int64? {
    guard let screen = selectedScreen else { return nil }
    return selected?.matches.first { $0.shows(screen.id) }?.id
  }

  func toggleMatches(of id: String) {
    if expandedIDs.remove(id) == nil { expandedIDs.insert(id) }
  }

  /// Selects a result and shows the screen one of its matches was read from.
  func showMatch(_ matchID: Int64, of rowID: String) {
    select(rowID)
    guard let row = selected, let match = row.matches.first(where: { $0.id == matchID }) else { return }
    showScreen(row.screenIndex(of: match))
  }

  /// A row's matches as listed under it, when they are.
  private func listedMatches(of row: SearchRow) -> [SearchMatch]? {
    expandedIDs.contains(row.id) && row.matches.count > 1 ? row.matchesNewestFirst : nil
  }

  /// Moves through the selected result's screens; positive is older.
  func stepScreen(by step: Int) {
    showScreen(screenIndex + step)
  }

  func showScreen(_ index: Int) {
    guard let count = selected?.screens.count, count > 0 else { return }
    hasChosen = true
    screenIndex = min(max(0, index), count - 1)
  }
}
