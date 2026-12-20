import Foundation

/// Answers `search_timescroll` from the app's own, already opened, database.
enum MCPSearchHandler {
    static let ocrCharacterLimit = 50_000

    static func reply(to request: MCPBridge.SearchRequest) -> MCPBridge.SearchResponse {
        let args = SearchArgs(query: request.query,
                              maxResults: request.maxResults,
                              includeImages: request.includeImages,
                              startMs: request.startMs,
                              endMs: request.endMs,
                              textOnly: request.textOnly,
                              apps: request.apps,
                              imageMaxPixel: request.imageMaxPixel)
        let result = BlockingResult<[RowOut]>()
        Task.detached(priority: .userInitiated) {
            do {
                result.set(.success(try await SearchFacade().run(args, ocrLimit: ocrCharacterLimit)))
            } catch {
                result.set(.failure(error))
            }
        }
        switch result.wait() {
        case .success(let rows):
            let include = TimeWarpSettings.isIncludedInMCP()
            return .init(rows: rows.map { MCPPlacesAnnotator.row($0, include: include) }, error: nil,
                         matches: MCPPlacesAnnotator.matches(for: request, include: include))
        case .failure(let error):
            // The vault can lock while a search is running.
            let locked = (error as NSError).domain == "TimeScroll.Vault"
            return .init(rows: nil, error: locked ? MCPBridgeDispatcher.lockedMessage : error.localizedDescription)
        }
    }
}

/// Hands an async result to a blocking caller on a background thread.
private final class BlockingResult<Value>: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: Result<Value, Error>?

    func set(_ value: Result<Value, Error>) {
        self.value = value
        semaphore.signal()
    }

    func wait() -> Result<Value, Error> {
        semaphore.wait()
        return value!
    }
}
