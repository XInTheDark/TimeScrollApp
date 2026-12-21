import AppKit
import SwiftUI

/// Per-tile actions available on hover and context menu in `All` displays mode so every action
/// explicitly targets a single monitor's snapshot.
struct MultiDisplayTileActions {
  var copyImage: (SnapshotMeta, NSImage?) -> Void
  var copyText: (SnapshotMeta) -> Void
  var save: (SnapshotMeta, NSImage?) -> Void
  var reveal: (SnapshotMeta) -> Void
  var delete: (SnapshotMeta) -> Void
}

/// Spatial side-by-side view of every display active at the current timeline moment.
/// Clicking any monitor focuses it full-size at the exact same timestamp.
struct MultiDisplayStageView: View {
  let frames: [ResolvedDisplayFrame]
  var preloadedImages: [String: NSImage] = [:]
  var highlightRectsByKey: [String: [CGRect]] = [:]
  var tileActions: MultiDisplayTileActions? = nil
  let onFocusDisplay: (String) -> Void

  @State private var loadedImages: [String: NSImage] = [:]
  @State private var aspectRatios: [String: CGFloat] = [:]
  @State private var loadingKeys: Set<String> = []

  var body: some View {
    GeometryReader { geo in
      let displays = frames.map(\.display)
      let layouts = DisplayLayoutPlanner.layout(
        displays: displays,
        aspectRatios: effectiveAspectRatios,
        in: geo.size,
        insets: DisplayLayoutPlanner.EdgeInsets(top: 56, leading: 20, bottom: 72, trailing: 20),
        spacing: 14
      )
      let frameByKey = Dictionary(uniqueKeysWithValues: frames.map { ($0.display.key, $0) })

      ZStack(alignment: .topLeading) {
        ForEach(layouts) { tile in
          if let resolved = frameByKey[tile.id] {
            DisplayStageTile(frame: resolved,
                             image: preloadedImages[tile.id] ?? loadedImages[tile.id],
                             isLoading: loadingKeys.contains(tile.id) && preloadedImages[tile.id] == nil,
                             highlightRects: highlightRectsByKey[tile.id] ?? [],
                             actions: tileActions,
                             onSelect: { onFocusDisplay(resolved.display.key) })
              .frame(width: tile.rect.width, height: tile.rect.height)
              .offset(x: tile.rect.minX, y: tile.rect.minY)
          }
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
    }
    .task(id: loadKey) {
      await loadVisibleFrames()
    }
  }

  private var loadKey: [String] {
    frames.map { "\($0.display.key):\($0.meta.id)" }
  }

  private var effectiveAspectRatios: [String: CGFloat] {
    var result = aspectRatios
    for (key, img) in preloadedImages where img.size.height > 0 {
      result[key] = img.size.width / img.size.height
    }
    return result
  }

  @MainActor
  private func loadVisibleFrames() async {
    let activeKeys = Set(frames.map(\.display.key))
    loadedImages = loadedImages.filter { activeKeys.contains($0.key) }
    loadingKeys = activeKeys.filter { preloadedImages[$0] == nil }

    await withTaskGroup(of: (String, NSImage?).self) { group in
      for frame in frames where preloadedImages[frame.display.key] == nil {
        let key = frame.display.key
        let meta = frame.meta
        group.addTask(priority: .userInitiated) {
          let img = Self.loadFrameImage(meta: meta)
          return (key, img)
        }
      }

      for await (key, image) in group {
        if Task.isCancelled { return }
        loadingKeys.remove(key)
        if let image {
          loadedImages[key] = image
          if image.size.height > 0 {
            aspectRatios[key] = image.size.width / image.size.height
          }
        } else {
          loadedImages.removeValue(forKey: key)
        }
      }
    }
  }

  private nonisolated static func loadFrameImage(meta: SnapshotMeta) -> NSImage? {
    if let full = SnapshotFrameImage.load(path: meta.path, startedAtMs: meta.startedAtMs) {
      return full
    }
    if let thumbPath = meta.thumbPath {
      return SnapshotFrameImage.load(path: thumbPath, startedAtMs: meta.startedAtMs)
    }
    return nil
  }
}

private struct DisplayStageTile: View {
  let frame: ResolvedDisplayFrame
  let image: NSImage?
  let isLoading: Bool
  let highlightRects: [CGRect]
  let actions: MultiDisplayTileActions?
  let onSelect: () -> Void

  @State private var isHovering = false

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Button(action: onSelect) {
        ZStack(alignment: .bottomLeading) {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.black.opacity(0.88))

          if let image {
            GeometryReader { geo in
              let fitted = Self.aspectFitRect(imageSize: image.size, in: geo.size)
              ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                  .resizable()
                  .frame(width: fitted.width, height: fitted.height)
                  .offset(x: fitted.minX, y: fitted.minY)

                if !highlightRects.isEmpty {
                  Canvas { ctx, _ in
                    for r in highlightRects {
                      let rect = CGRect(
                        x: fitted.minX + r.origin.x * fitted.width,
                        y: fitted.minY + (1 - r.origin.y - r.size.height) * fitted.height,
                        width: r.size.width * fitted.width,
                        height: r.size.height * fitted.height
                      )
                      ctx.fill(Path(rect), with: .color(Color.yellow.opacity(0.22)))
                      ctx.stroke(Path(rect), with: .color(.yellow), lineWidth: 1.5)
                    }
                  }
                  .allowsHitTesting(false)
                }
              }
              .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
          } else if isLoading {
            ProgressView()
              .controlSize(.small)
              .environment(\.colorScheme, .dark)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            Text("Frame unavailable")
              .font(.caption)
              .foregroundStyle(Color.white.opacity(0.65))
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }

          tileLabel
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(borderColor, lineWidth: borderWidth)
        )
        .shadow(color: .black.opacity(isHovering ? 0.28 : 0.16), radius: isHovering ? 10 : 6, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      .buttonStyle(.plain)
      .help("Focus \(frame.label)")
      .accessibilityLabel("Focus \(frame.label)")

      if isHovering, let actions {
        tileActionBar(actions: actions)
          .padding(8)
          .transition(.opacity)
      }
    }
    .onHover { isHovering = $0 }
    .contextMenu {
      Button("Focus \(frame.label)", action: onSelect)
      if let actions {
        Divider()
        Button("Copy Image") { actions.copyImage(frame.meta, image) }
        Button("Copy Text") { actions.copyText(frame.meta) }
        Button("Save Snapshot…") { actions.save(frame.meta, image) }
        Button("Show in Finder") { actions.reveal(frame.meta) }
        Divider()
        Button("Delete Snapshot…", role: .destructive) { actions.delete(frame.meta) }
      }
    }
  }

  private func tileActionBar(actions: MultiDisplayTileActions) -> some View {
    HStack(spacing: 2) {
      Menu {
        Button("Copy Image") { actions.copyImage(frame.meta, image) }
        Button("Copy Text") { actions.copyText(frame.meta) }
      } label: {
        Image(systemName: "doc.on.doc")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.white)
          .frame(width: 24, height: 22)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Copy from \(frame.label)")
      .accessibilityLabel("Copy from \(frame.label)")

      Button {
        actions.save(frame.meta, image)
      } label: {
        Image(systemName: "square.and.arrow.down")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.white)
          .frame(width: 24, height: 22)
      }
      .buttonStyle(.plain)
      .help("Save \(frame.label)")
      .accessibilityLabel("Save \(frame.label)")

      Menu {
        Button("Show in Finder") { actions.reveal(frame.meta) }
        Divider()
        Button("Delete Snapshot…", role: .destructive) { actions.delete(frame.meta) }
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.white)
          .frame(width: 24, height: 22)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("More actions for \(frame.label)")
      .accessibilityLabel("More actions for \(frame.label)")
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.74)))
    .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
  }

  private static func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
      return CGRect(origin: .zero, size: container)
    }
    let scale = min(container.width / imageSize.width, container.height / imageSize.height)
    let w = imageSize.width * scale
    let h = imageSize.height * scale
    return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
  }

  private var tileLabel: some View {
    HStack(spacing: 5) {
      Text("\(frame.shortcutNumber)")
        .font(.system(size: 10, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .frame(width: 16, height: 16)
        .background(Circle().fill(frame.isSelected ? Color.accentColor : Color.white.opacity(0.22)))

      Text(frame.label)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .truncationMode(.tail)

      if let appName = frame.meta.appName, !appName.isEmpty {
        Text(appName)
          .font(.system(size: 11))
          .foregroundStyle(.white.opacity(0.75))
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))
    .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
  }

  private var borderColor: Color {
    if isHovering { return Color.accentColor.opacity(0.85) }
    if frame.isSelected { return Color.accentColor.opacity(0.55) }
    return Color.primary.opacity(0.16)
  }

  private var borderWidth: CGFloat {
    (isHovering || frame.isSelected) ? 1.5 : 1
  }
}
