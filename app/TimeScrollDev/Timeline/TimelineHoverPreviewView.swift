import SwiftUI
import AppKit

final class HoverPreviewViewModel: ObservableObject {
    @Published var thumbnail: NSImage? = nil
    @Published var appIcon: NSImage? = nil
    @Published var appName: String = ""
    @Published var date: Date = Date()
    @Published var isLoading: Bool = true
    @Published var session: ActivitySession? = nil
    @Published var sessionContent: SessionHoverContent? = nil
    @Published var sessionIcons: [String: NSImage] = [:]

    static let baseHeight: CGFloat = 220

    func setSession(_ session: ActivitySession?, icons: [String: NSImage]) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.session = session
            self.sessionContent = session.map(SessionHoverContent.init(session:))
            self.sessionIcons = icons
        }
    }

    func update(thumbnail: NSImage?, appIcon: NSImage?, appName: String, date: Date, isLoading: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            self.thumbnail = thumbnail
            self.appIcon = appIcon
            self.appName = appName
            self.date = date
            self.isLoading = isLoading
        }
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
            if let content = viewModel.sessionContent {
                Divider().padding(.top, 2)
                SessionHoverSection(content: content, icons: viewModel.sessionIcons)
            }
        }
        .padding(8)
        .frame(width: SessionHoverContent.width,
               height: HoverPreviewViewModel.baseHeight + (viewModel.sessionContent?.height ?? 0))
    }

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}
