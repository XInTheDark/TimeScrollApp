import SwiftUI

/// A recording: its transcript with the words marked, and playback.
struct SearchAudioPreview: View {
  let screen: SnapshotMeta
  let matcher: SearchTermMatcher

  @StateObject private var playback = AudioPlaybackController()
  @State private var transcript: String?
  @State private var hasLoaded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ScrollView {
        Group {
          if let transcript, !transcript.isEmpty {
            Text(SearchSnippetText.attributed(transcript, matcher: matcher))
              .textSelection(.enabled)
          } else if hasLoaded {
            Text("No transcript available yet.").foregroundStyle(.secondary)
          }
        }
        .font(.title3)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: 10) {
        Button { playback.togglePlayback() } label: {
          Label(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .disabled(!hasLoaded)
        ProgressView(value: min(playback.currentTime, playback.duration), total: max(1, playback.duration))
        Text(duration).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
    }
    .padding(24)
    .task { await load() }
    .onDisappear { playback.stop() }
  }

  private var duration: String {
    let seconds = Int((screen.audioDurationMs ?? 0) / 1000)
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  private func load() async {
    let id = screen.id
    let asset = await Task.detached(priority: .userInitiated) { try? DB.shared.audioAsset(forSnapshotId: id) }.value
    guard !Task.isCancelled else { return }
    transcript = asset?.transcriptSegments.map(\.text).joined(separator: " ")
    playback.load(url: URL(fileURLWithPath: asset?.path ?? screen.path))
    hasLoaded = true
  }
}
