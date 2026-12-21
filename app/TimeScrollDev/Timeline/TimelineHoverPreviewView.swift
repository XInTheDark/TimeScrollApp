import SwiftUI
import AppKit

struct MultiDisplayHoverItem: Identifiable {
    let id: String
    let label: String
    let appName: String
    var appIcon: NSImage?
    var thumbnail: NSImage?
    var isLoading: Bool
    let isHighlighted: Bool
}

final class HoverPreviewViewModel: ObservableObject {
    @Published var thumbnail: NSImage? = nil
    @Published var appIcon: NSImage? = nil
    @Published var appName: String = ""
    @Published var displayName: String? = nil
    @Published var date: Date = Date()
    @Published var isLoading: Bool = true
    @Published var multiDisplayItems: [MultiDisplayHoverItem] = []
    @Published var session: ActivitySession? = nil
    @Published var sessionContent: SessionHoverContent? = nil
    @Published var sessionIcons: [String: NSImage] = [:]

    static let baseHeight: CGFloat = 220
    static let multiDisplayBaseHeight: CGFloat = 178

    var isMultiDisplay: Bool { multiDisplayItems.count > 1 }

    var popoverWidth: CGFloat {
        guard isMultiDisplay else { return SessionHoverContent.width }
        let count = min(4, multiDisplayItems.count)
        let tileWidth = Self.tileWidth(forCount: count)
        let spacing = CGFloat(max(0, count - 1)) * 8
        return max(SessionHoverContent.width, CGFloat(count) * tileWidth + spacing + 16)
    }

    var popoverHeight: CGFloat {
        let base = isMultiDisplay ? Self.multiDisplayBaseHeight : Self.baseHeight
        return base + (sessionContent?.height ?? 0)
    }

    static func tileWidth(forCount count: Int) -> CGFloat {
        switch count {
        case ...2: return 176
        case 3: return 152
        default: return 132
        }
    }

    func setSession(_ session: ActivitySession?, icons: [String: NSImage]) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.session = session
            self.sessionContent = session.map(SessionHoverContent.init(session:))
            self.sessionIcons = icons
        }
    }

    func update(thumbnail: NSImage?, appIcon: NSImage?, appName: String, displayName: String? = nil, date: Date, isLoading: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.multiDisplayItems = []
            self.thumbnail = thumbnail
            self.appIcon = appIcon
            self.appName = appName
            self.displayName = displayName
            self.date = date
            self.isLoading = isLoading
        }
    }

    func updateMultiDisplay(items: [MultiDisplayHoverItem], date: Date) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.multiDisplayItems = items
            self.thumbnail = nil
            self.appIcon = nil
            self.appName = ""
            self.displayName = nil
            self.date = date
            self.isLoading = false
        }
    }

    func setMultiDisplayThumbnail(_ img: NSImage?, for displayKey: String) {
        guard let idx = multiDisplayItems.firstIndex(where: { $0.id == displayKey }) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            multiDisplayItems[idx].thumbnail = img
            multiDisplayItems[idx].isLoading = false
        }
    }

    func setMultiDisplayLoading(_ loading: Bool, for displayKey: String) {
        guard let idx = multiDisplayItems.firstIndex(where: { $0.id == displayKey }) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            multiDisplayItems[idx].isLoading = loading
        }
    }

    func setMultiDisplayAppIcon(_ icon: NSImage, for displayKey: String) {
        guard let idx = multiDisplayItems.firstIndex(where: { $0.id == displayKey }) else { return }
        multiDisplayItems[idx].appIcon = icon
    }

    func setThumbnail(_ img: NSImage?) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.thumbnail = img
            self.isLoading = false
        }
    }

    func setLoading(_ loading: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.isLoading = loading
        }
    }
}

struct HoverPreviewView: View {
    @ObservedObject var viewModel: HoverPreviewViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if viewModel.isMultiDisplay {
                multiDisplayBody
            } else {
                singleDisplayBody
            }
            if let content = viewModel.sessionContent {
                Divider().padding(.top, 2)
                SessionHoverSection(content: content, icons: viewModel.sessionIcons)
            }
        }
        .padding(8)
        .frame(width: viewModel.popoverWidth, height: viewModel.popoverHeight)
    }

    @ViewBuilder
    private var singleDisplayBody: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
                .frame(width: 240, height: 160)
                .cornerRadius(6)

            if let img = viewModel.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 240, maxHeight: 160)
                    .cornerRadius(6)
                    .overlay(alignment: .topLeading) {
                        if let displayName = viewModel.displayName, !displayName.isEmpty {
                            displayBadge(displayName)
                                .padding(6)
                        }
                    }
            } else if !viewModel.isLoading {
                Text("No preview").foregroundColor(.secondary)
            }
        }
        HStack(spacing: 6) {
            if let icon = viewModel.appIcon {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16).cornerRadius(3)
            }
            Text(viewModel.appName)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(Self.df.string(from: viewModel.date)).font(.caption2).foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var multiDisplayBody: some View {
        let visibleItems = Array(viewModel.multiDisplayItems.prefix(4))
        let tileWidth = HoverPreviewViewModel.tileWidth(forCount: visibleItems.count)
        HStack(spacing: 8) {
            ForEach(visibleItems) { item in
                VStack(alignment: .leading, spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: tileWidth, height: 108)

                        if let img = item.thumbnail {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: tileWidth, maxHeight: 108)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        } else if !item.isLoading {
                            Text("No preview")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        displayBadge(item.label)
                            .padding(4)
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(item.isHighlighted ? Color.accentColor : Color.primary.opacity(0.12),
                                          lineWidth: item.isHighlighted ? 1.5 : 0.75)
                    )

                    HStack(spacing: 4) {
                        if let icon = item.appIcon {
                            Image(nsImage: icon).resizable().frame(width: 12, height: 12).cornerRadius(2)
                        }
                        Text(item.appName)
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(width: tileWidth, alignment: .leading)
                }
            }
        }
        HStack(spacing: 6) {
            if viewModel.multiDisplayItems.count > 4 {
                Text("+\(viewModel.multiDisplayItems.count - 4) more")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            Text(Self.df.string(from: viewModel.date))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private func displayBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.72)))
    }

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}
