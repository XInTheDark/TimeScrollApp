import AppKit

/// A screen snapshot's full image, from wherever it is stored. Blocking, so for background use;
/// nothing is returned while the vault is locked.
enum SnapshotFrameImage {
  static func load(path: String, startedAtMs: Int64) -> NSImage? {
    let url = URL(fileURLWithPath: path)
    guard let access = VaultMediaAccess.token(for: url) else { return nil }
    // The newest frame of a live segment isn't in its file until the next one arrives.
    let image = HEVCLiveFrameCache.shared.image(path: url, startedAtMs: startedAtMs) ?? decode(url, startedAtMs: startedAtMs)
    return VaultMediaAccess.isCurrent(access, for: url) ? image : nil
  }

  private static func decode(_ url: URL, startedAtMs: Int64) -> NSImage? {
    let video = { HEVCFrameExtractor.image(forPath: url, startedAtMs: startedAtMs, format: "hevc") }
    switch url.pathExtension.lowercased() {
    case "mov", "mp4":
      return video()
    case "tse":
      // The cleartext header says what is sealed inside.
      guard let header = try? FileCrypter.shared.peekTSEHeader(at: url) else { return nil }
      if header.mime.hasPrefix("video/") { return video() }
      guard header.mime.hasPrefix("image/"), VaultKeys.shared.isUnlocked,
            let (_, data) = try? FileCrypter.shared.decryptTSE(at: url) else { return nil }
      return NSImage(data: data)
    default:
      return NSImage(contentsOf: url)
    }
  }
}
