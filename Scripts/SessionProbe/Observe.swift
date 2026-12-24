// This file is appended only to a disposable simulator copy of Client.swift.
// The host can produce just its own red/blue panel. Inspect a single pixel
// of the presentation tree and transmit no image data back to the test.
private var step = 0
private var colors = [Bool]()
private var lastStage: UUID?
private var complete = false
private var changing = false

extension Client {
  func connectProbe() {
    let env = ProcessInfo.processInfo.environment
    guard let value = env["GLASS_PROBE_PORT"], let port = NWEndpoint.Port(value),
      let encoded = env["GLASS_PROBE_SECRET"], let key = Data(base64Encoded: encoded),
      key.count == 32
    else { return }
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
    let channel = GlassCore.Link(
      NWConnection(to: endpoint, using: NetworkPolicy.parameters(key, nearby: false)))
    target = Mac(name: "Window test", endpoint: endpoint)
    accepted = true
    started = now
    heartbeat = now
    link = channel
    channel.received = { [weak self] packet in
      guard let self else { return }
      self.receive(packet)
      if let option = self.windows?.first, step == 1 { self.watch(option) }
    }
    observeProbe = { [weak self] image in self?.sample(image) }
    channel.start()
  }

  private func sample(_ image: CGImage) {
    guard !complete, let stream, !control, presented, image.width == 480, image.height == 300,
      let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
    else { return }
    if stream != lastStage {
      lastStage = stream
      colors.removeAll()
      changing = false
    }
    guard !changing else { return }
    let center = image.bytesPerRow * 150 + 240 * 4
    let delta = Int(bytes[center]) - Int(bytes[center + 2])
    if abs(delta) > 50, colors.last != (delta > 0) { colors.append(delta > 0) }
    guard colors.count >= 6 else { return }
    changing = true
    switch step {
    case 0 where display?.window == nil:
      step = 1
      showMenu()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.loadWindows() }
    case 1 where display?.window != nil:
      step = 2
      profile(.economy)
    case 2 where display?.profile == .economy && display?.window != nil:
      step = 3
      select(1, .h264)
    case 3 where display?.window == nil:
      complete = true
      link?.send(.end("verified"))
    default: link?.send(.end("Unexpected stream"))
    }
  }
}
var observeProbe: ((CGImage) -> Void)?
