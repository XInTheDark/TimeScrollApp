import SwiftUI
import AppKit

/// A snapshot's thumbnail, whole.
struct SearchResultThumbnailView: View {
    let row: SearchResult
    let maxPixel: Int
    var width: CGFloat? = nil
    var height: CGFloat? = nil

    @State private var loadedThumb: NSImage? = nil
    @State private var loadStarted: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.gray.opacity(0.08))

            if row.captureKind == .audio {
                audioPlaceholder
            } else if let image = loadedThumb {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .scaleEffect(0.75)
            }
        }
        .frame(width: width, height: height)
        .aspectRatio((width != nil && height != nil) ? nil : 16 / 10, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
        .onAppear(perform: startLoadingIfNeeded)
    }

    private var audioPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: row.audioSourceKind?.systemImage ?? row.captureKind.systemImage)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(row.audioSourceKind?.shortDisplayName ?? row.captureKind.displayName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startLoadingIfNeeded() {
        guard row.captureKind != .audio else { return }
        guard !loadStarted else { return }
        loadStarted = true

        let url = URL(fileURLWithPath: row.path)
        let ext = url.pathExtension.lowercased()
        let pixelSize = CGFloat(maxPixel)

        func assign(_ image: NSImage?) {
            guard let image else { return }
            DispatchQueue.main.async {
                loadedThumb = image
            }
        }

        func loadMainImage() {
            ThumbnailCache.shared.thumbnailAsync(for: url, maxPixel: pixelSize) { assign($0) }
        }

        func loadVideoFrame() {
            ThumbnailCache.shared.hevcThumbnail(for: url, startedAtMs: row.startedAtMs, maxPixel: pixelSize) { image in
                if let image {
                    assign(image)
                } else {
                    loadMainImage()
                }
            }
        }

        if let thumbPath = row.thumbPath {
            ThumbnailCache.shared.thumbnailAsync(for: URL(fileURLWithPath: thumbPath), maxPixel: pixelSize) { image in
                if let image {
                    assign(image)
                } else if ["mov", "mp4", "tse"].contains(ext) {
                    loadVideoFrame()
                } else {
                    loadMainImage()
                }
            }
            return
        }

        if ["mov", "mp4", "tse"].contains(ext) {
            loadVideoFrame()
            return
        }

        loadMainImage()
    }
}
