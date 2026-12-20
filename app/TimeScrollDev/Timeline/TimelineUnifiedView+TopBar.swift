import SwiftUI
import AppKit

/// The bar above the snapshot: capture, search, the vault lock and zoom.
extension TimelineUnifiedView {
    var topBar: some View {
        HStack(spacing: 12) {
            TimelineCaptureButton(appState: appState, settings: settings)

            TimelineToolbarSection {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search snapshots", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFieldFocused)
                    .frame(maxWidth: .infinity)
                    .submitLabel(.search)
                    .onSubmit { showResults() }

                aiSearchButton

                Divider().frame(height: 22)

                if !showingResults {
                Button {
                    showFilters.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: activeFilterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        Text("Filters")
                        if activeFilterCount > 0 {
                            TimelineToolbarCountBadge(count: activeFilterCount)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .popover(isPresented: $showFilters, arrowEdge: .bottom) {
                    TimelineFiltersPopover(model: model, startDate: $startDate, endDate: $endDate,
                                           onDone: { showFilters = false })
                        .padding(12)
                        .frame(minWidth: 400)
                }
                }

                Menu {
                    Button("Show Results") { showResults() }
                    Button("Search & Jump") { searchAndJump() }
                        .keyboardShortcut(.return, modifiers: [.command])
                } label: {
                    Text("Search")
                } primaryAction: {
                    showResults()
                }
                .menuStyle(.borderedButton)
                .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity)

            if settings.vaultEnabled {
                TimelineToolbarSection {
                    if vault.queuedCount > 0 {
                        Label("\(vault.queuedCount) waiting", systemImage: "tray.and.arrow.down.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .help(VaultQueueText.waiting(vault.queuedCount))
                    }

                    Button(vault.isUnlocked ? "Lock" : "Unlock…") {
                        if vault.isUnlocked {
                            Task { await vault.lock() }
                        } else {
                            Task { await vault.unlock(presentingWindow: NSApp.keyWindow) }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }

            TimelineToolbarSection {
                TimelineZoomControls(model: model)

                Divider().frame(height: 22)

                TimelineViewOptionsMenu(followLatest: $model.followLatest)
            }
            .fixedSize(horizontal: true, vertical: false)

            if settings.debugMode {
                Button("Debug DB") { debugOpen = true }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .sheet(isPresented: $debugOpen) { DebugView() }
    }
}
