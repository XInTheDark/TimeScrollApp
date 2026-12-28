import Foundation

/// A reply the helper can check: which kind of request it answers, and whether it failed.
protocol MCPBridgeReply: Decodable {
    var kind: String? { get }
    var error: String? { get }
}

/// Messages for the tools added after search. A search is still sent bare, exactly as before,
/// so an older helper and a newer app (or the reverse) keep searching. Every other request is
/// wrapped in an `Envelope`, and its reply repeats the `kind`: an app too old to know the kind
/// answers without one, which is how the helper tells.
extension MCPBridge {
    enum Kind {
        static let screenAt = "screen_at"
        static let activity = "activity"
        static let summaries = "summaries"
    }

    struct Envelope<Payload: Codable>: Codable {
        let kind: String
        let payload: Payload
    }

    /// Reads only the kind, to choose how to decode the rest.
    struct KindProbe: Decodable {
        let kind: String?
    }

    /// The failure form of any reply.
    struct ErrorReply: Codable {
        let kind: String?
        let error: String
    }

    struct ScreenAtRequest: Codable, Equatable {
        let timeMs: Int64
        let toleranceSeconds: Int
        let includeImage: Bool
        let imageMaxPixel: Int?
    }

    struct ScreenAtReply: Codable, MCPBridgeReply {
        struct Screen: Codable {
            let time: String
            let link: String
            /// How long before the requested time this capture was taken.
            let secondsFromRequest: Int
            /// The capture is older than the tolerance, but capture ran from then until the
            /// requested time without seeing a change.
            let screenUnchanged: Bool
            let app: String
            var display: String? = nil
            var place: Place? = nil
            let ocrText: String
            var imageJPEG: Data? = nil
        }

        var kind: String? = Kind.screenAt
        var error: String? = nil
        var requestedTime: String? = nil
        /// Nil when nothing was captured close enough before the requested time.
        var screen: Screen? = nil
        /// Additional displays active at the same moment on multi-monitor setups.
        var additionalScreens: [Screen]? = nil
        var nearestBefore: String? = nil
        var nearestAfter: String? = nil
    }

    struct ActivityRequest: Codable, Equatable {
        let fromMs: Int64
        let toMs: Int64
        let maxApps: Int
        let includeSessions: Bool
        let includePagesAndFiles: Bool
    }

    struct ActivityReply: Codable, MCPBridgeReply {
        struct App: Codable {
            let app: String
            let bundleId: String?
            let seconds: Int64
        }

        struct Session: Codable {
            let start: String
            let end: String
            let link: String
            let apps: [String]
            let keywords: [String]
        }

        struct PlaceTime: Codable {
            let place: Place
            let seconds: Int64
        }

        var kind: String? = Kind.activity
        var error: String? = nil
        var from: String? = nil
        var to: String? = nil
        var recordedSeconds: Int64? = nil
        var apps: [App]? = nil
        var otherSeconds: Int64? = nil
        /// Nil when sessions were not asked for or the range is too long for them.
        var sessions: [Session]? = nil
        var sessionsTruncated: Bool? = nil
        /// Nil when not asked for or the user has not allowed pages and files over MCP.
        var pagesAndFiles: [PlaceTime]? = nil
        var pagesAndFilesTruncated: Bool? = nil
        var daysWithoutRecording: [String]? = nil
    }
}

extension MCPBridge.SearchResponse: MCPBridgeReply {
    var kind: String? { nil }
}
