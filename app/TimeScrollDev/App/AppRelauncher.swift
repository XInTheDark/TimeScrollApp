import AppKit

/// Quits TimeScroll and opens it again once this process has exited.
/// macOS only reports a new Screen Recording grant to a freshly launched process.
enum AppRelauncher {
  /// Upper bound on the wait, so a quit that never finishes cannot leave the helper running forever.
  static let maxWaitSeconds = 30

  @MainActor
  static func relaunch() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let script = """
    i=0
    while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt "$3" ]; do /bin/sleep 0.2; i=$((i+1)); done
    /usr/bin/open "$2"
    """
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script, "sh", String(pid), Bundle.main.bundleURL.path, String(maxWaitSeconds * 5)]
    do {
      try process.run()
    } catch {
      return
    }
    NSApp.terminate(nil)
  }
}
