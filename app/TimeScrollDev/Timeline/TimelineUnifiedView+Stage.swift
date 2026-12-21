import SwiftUI
import AppKit

/// The snapshot area and the timeline strip under it.
extension TimelineUnifiedView {
    var centerStage: some View {
        ZStack {
            if settings.vaultEnabled && !vault.isUnlocked {
                LockedView()
            } else {
            // Use the applied model.query (not the in-flight text field value)
            Group {
                if showingResults {
                    resultsStage
                } else {
                    VStack(spacing: 0) {
                        if isViewingResult {
                            searchReturnBar
                            Divider()
                        }
                        CaptureStageView(model: model, globalQuery: model.query, menuActions: menuActions)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Loading overlay
            if model.isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                    Text("Loading snapshots\nPlease wait…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .background(.ultraThinMaterial)
                .cornerRadius(10)
            }
        }
        .frame(minHeight: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var bottomTimeline: some View {
        VStack(spacing: 0) {
            TimelineResizeHandle()
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if timelineResizeStartHeight == nil {
                                timelineResizeStartHeight = clampedTimelineHeight
                            }
                            let baseHeight = timelineResizeStartHeight ?? clampedTimelineHeight
                            storedTimelineHeight = min(280, max(92, baseHeight - value.translation.height))
                        }
                        .onEnded { _ in
                            timelineResizeStartHeight = nil
                        }
                )

            ZStack(alignment: .bottomTrailing) {
                if settings.vaultEnabled && !vault.isUnlocked {
                    // Locked: no history surface at all (removing the bar also closes its hover preview).
                    Color.clear.frame(height: timelineCanvasHeight)
                } else {
                    TimelineBarContainer(model: model,
                                         isCompressed: compressedTimeline,
                                         invertScrollDirection: invertTimelineScrollDirection,
                                         visibleCaptureKinds: visibleTimelineCaptureKinds,
                                         showsSessions: showTimelineSessions,
                                         sessions: sessionLoader.sessions,
                                         sessionsRevision: sessionLoader.revision,
                                         showsWarpPoints: showsWarpPoints,
                                         warpPoints: warpPointLoader.points,
                                         warpPointsRevision: warpPointLoader.revision,
                                         searchMarks: search.timelineMarks,
                                         searchMarksRevision: search.timelineMarksRevision,
                                         selectedSearchRow: search.selectedID,
                                         onSearchMark: openSearchMark,
                                         rangeSelection: rangeSelection,
                                         onFocusDisplay: { key in model.selectDisplay(key) },
                                         onJump: { time, preferredCaptureKind, preferredDisplayKey in
                                             model.jump(to: time,
                                                        preferredCaptureKind: preferredCaptureKind,
                                                        preferredDisplayKey: preferredDisplayKey,
                                                        visibleCaptureKinds: visibleTimelineCaptureKinds)
                                         })
                        .frame(height: timelineCanvasHeight)
                }

                HStack(spacing: 10) {
                    TimelineSelectButton(selection: rangeSelection)
                        .controlSize(.small)
                        .disabled(settings.vaultEnabled && !vault.isUnlocked)

                    Button(action: { jumpToEnd() }) {
                        Image(systemName: "chevron.right.to.line")
                    }
                    .buttonStyle(.plain)
                    .help("Jump to latest")
                    .accessibilityLabel("Jump to latest")
                }
                .padding(8)
            }
        }
        .frame(height: bottomTimelineHeight)
    }
}
