import Foundation

/// The bridge's socket file on disk. Two TimeScroll processes for the same user share one path,
/// so the server asks this who is answering there before it takes the path, and whether the file
/// is still its own before it removes it.
struct MCPBridgeSocketFile {
  /// What tells one socket file from another put in its place.
  struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t
  }

  let url: URL

  var identity: Identity? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return Identity(device: info.st_dev, inode: info.st_ino)
  }

  /// True when a server accepts connections at the path. A file left by a process that has gone
  /// refuses them.
  var hasLiveListener: Bool {
    guard var address = try? MCPBridge.socketAddress(for: url) else { return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    } == 0
  }

  func remove() {
    unlink(url.path)
  }
}
