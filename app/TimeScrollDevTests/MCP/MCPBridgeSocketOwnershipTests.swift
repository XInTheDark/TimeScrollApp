import Foundation
import Testing
@testable import TimeScroll

/// Two TimeScroll processes for one user share a socket path. The one already answering keeps
/// it, and one whose socket was displaced takes the path back.
@Suite(.serialized)
struct MCPBridgeSocketOwnershipTests {
  /// Short, because a socket path is limited to about a hundred bytes.
  private func socketURL() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("ts-\(UUID().uuidString.prefix(8)).sock")
  }

  /// Binds a socket at the path and closes it without removing the file, as a killed process does.
  private func leaveDeadSocket(at url: URL) throws {
    unlink(url.path)
    var address = try MCPBridge.socketAddress(for: url)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(fd >= 0)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    #expect(bound == 0)
    close(fd)
  }

  /// A helper killed right after connecting used to take the app down with it: the reply was
  /// written to a closed socket, and the signal for that ended the process.
  @Test func aClientThatHangsUpAtOnceDoesNotEndTheProcess() async throws {
    let url = socketURL()
    let file = MCPBridgeSocketFile(url: url)
    let server = MCPBridgeServer(socketURL: url)
    defer { server.stop(); unlink(url.path) }
    server.start()
    // Faster than they are answered, so some are refused once the backlog fills; that is fine.
    for _ in 0..<50 { _ = file.hasLiveListener }
    // The server answers again once the accepted ones are dealt with; how long that takes
    // depends on what else the machine is doing.
    var answers = false
    for _ in 0..<100 where !answers {
      try await Task.sleep(nanoseconds: 100_000_000)
      answers = file.hasLiveListener
    }
    #expect(server.isListening)
    #expect(answers)
  }

  @Test func aSecondServerLeavesTheRunningOneInPlace() {
    let url = socketURL()
    let file = MCPBridgeSocketFile(url: url)
    let first = MCPBridgeServer(socketURL: url)
    let second = MCPBridgeServer(socketURL: url)
    defer { first.stop(); second.stop(); unlink(url.path) }

    first.start()
    #expect(first.isListening)
    let identity = file.identity

    second.start()
    #expect(!second.isListening)
    #expect(file.identity == identity)
    #expect(file.hasLiveListener)

    // Stopping the one that never listened must not remove the other's socket.
    second.stop()
    #expect(file.hasLiveListener)
  }

  @Test func aSocketLeftByAProcessThatDiedIsReplaced() throws {
    let url = socketURL()
    let file = MCPBridgeSocketFile(url: url)
    try leaveDeadSocket(at: url)
    #expect(!file.hasLiveListener)

    let server = MCPBridgeServer(socketURL: url)
    defer { server.stop(); unlink(url.path) }
    server.start()
    #expect(server.isListening)
    #expect(file.hasLiveListener)
  }

  @Test func aDisplacedServerTakesThePathBack() throws {
    let url = socketURL()
    let file = MCPBridgeSocketFile(url: url)
    let server = MCPBridgeServer(socketURL: url)
    defer { server.stop(); unlink(url.path) }
    server.start()
    #expect(file.hasLiveListener)

    // Another process took the path and then died: the file is there, but nobody answers.
    try leaveDeadSocket(at: url)
    #expect(!file.hasLiveListener)

    server.ensureListening()
    #expect(server.isListening)
    #expect(file.hasLiveListener)

    // Nothing to do when it already owns the path: the same socket stays.
    let identity = file.identity
    server.ensureListening()
    #expect(file.identity == identity)
  }

  @Test func stoppingRemovesOnlyItsOwnSocket() throws {
    let url = socketURL()
    let file = MCPBridgeSocketFile(url: url)
    let server = MCPBridgeServer(socketURL: url)
    defer { unlink(url.path) }
    server.start()
    server.stop()
    #expect(file.identity == nil)

    server.start()
    try leaveDeadSocket(at: url)
    let other = file.identity
    server.stop()
    #expect(file.identity == other)
  }
}
