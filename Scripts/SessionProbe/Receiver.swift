import CoreVideo
import Foundation
import GlassCore
import Network

// A Mac decoder for the same five-stage protocol trial as the simulator.
// Confirms decoded changes only. The simulator observer checks presentation.
@main
final class Receiver {
  private var channel: GlassCore.Link!
  private var decoder: Decoder?
  private var current: UUID?
  private var restored = false
  private var ticket: UUID?
  private var mode = 0
  private var samples: [Bool] = []
  private var waiting = false
  private var stamp = 0.0
  private var heading: MenuHeading?

  static func main() {
    let receiver = Receiver()
    let config = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
      .split(whereSeparator: { $0.isWhitespace }).map(String.init)
    let connection = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(config[0])!,
      using: NetworkPolicy.parameters(Data(base64Encoded: config[1])!, nearby: false))
    let channel = GlassCore.Link(connection)
    receiver.channel = channel
    channel.received = { receiver.receive($0) }
    channel.closed = { exit(1) }
    channel.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(2) }
    RunLoop.main.run()
  }
  private func receive(_ packet: Packet) {
    switch packet {
    case .message(.mediaOffer(let ticket, let port, let key)):
      channel.joinMedia(ticket, port: port, key: key, route: .lan)
    case .message(.tick(let t)):
      stamp = t
      channel.send(.echo(t))
    case .message(.stream(let id, let display, _, let codec, let width, let height, let enabled)):
      guard channel.split, enabled == (mode == 4), width == 480, height == 300, id != current,
        (display.window != nil) == (mode == 1 || mode == 2),
        display.profile == (mode >= 2 ? .economy : .automatic)
      else { exit(3) }
      decoder = Decoder(codec, width: width, height: height)
      current = id
      samples.removeAll()
      waiting = false
    case .message(.windows(let id, let token, let options)):
      guard token == ticket, current == id, let target = options.first else { exit(4) }
      channel.send(.watchWindow(id, target.id))
    case .message(.context(let context)) where mode == 5:
      heading = context.headings?.first
    case .message(.workspace(let id, let request, let items)) where mode == 5:
      guard id == current, ticket == request, let item = items.first else { exit(8) }
      if restored {
        guard items.count == 2, item.active, items.allSatisfy(\.canPair) else { exit(12) }
        channel.send(.pairWorkspace(id, stamp, request, WindowPair(left: item.id, right: items[1].id)))
      } else {
        guard item.kind == .minimized else { exit(8) }
        channel.send(.focusWorkspace(id, stamp, request, item.id))
      }
    case .message(.workspaceResult(let id, let request, true)):
      guard id == current, ticket == request, let heading else { exit(9) }
      let command = UUID()
      ticket = command
      if !restored {
        restored = true
        channel.send(.listWorkspace(id, stamp, command))
        return
      }
      channel.send(.requestMenu(id, stamp, command, .heading(heading, nil)))
    case .message(.menuReply(let id, let request, .list("File", let rows, true))):
      guard id == current, ticket == request, let item = rows.first, item.enabled else { exit(10) }
      let command = UUID()
      ticket = command
      channel.send(.requestMenu(id, stamp, command, .choose(item.id)))
    case .message(.menuReply(let id, let request, .performed)):
      guard id == current, ticket == request else { exit(11) }
      channel.write(.message(.end("verified"))) { exit(0) }
    case .video(let frame):
      guard current == frame.stream, let decoder else { return }
      do {
        try decoder.decode(frame) { image in
          DispatchQueue.main.async { self.observe(frame, image) }
        }
      } catch { exit(5) }
    default: exit(6)
    }
  }
  private func observe(_ frame: VideoFrame, _ buffer: CVPixelBuffer?) {
    guard let buffer, let id = current, id == frame.stream, !waiting else { return }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let center = CVPixelBufferGetBytesPerRow(buffer) * 150 + 240 * 4
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.advanced(by: center).assumingMemoryBound(
      to: UInt8.self)
    let delta = Int(bytes[0]) - Int(bytes[2])
    if abs(delta) > 50, samples.last != (delta > 0) { samples.append(delta > 0) }
    channel.send(.ack(id, frame.number))
    guard samples.count == 6 else { return }
    print("Decoded six alternating samples in stream \(mode+1)")
    waiting = true
    mode += 1
    switch mode {
    case 1:
      let request = UUID()
      ticket = request
      channel.send(.listWindows(id, request))
    case 2: channel.send(.profile(id, .economy))
    case 3: channel.send(.select(1, .h264))
    case 4: channel.send(.refreshVideo(id))
    case 5:
      let request = UUID()
      ticket = request
      channel.send(.listWorkspace(id, stamp, request))
    default: exit(7)
    }
  }
}
