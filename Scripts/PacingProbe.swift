import CoreMedia
import CoreVideo
import Foundation
import GlassCore
import Network

// Paced synthetic NV12 content. Exercise the real TLS pair, encoder,
// decoder and credit window. No screen recording or input permissions.
@main final class PacingProbe {
  let key = NetworkPolicy.key(), id = UUID()
  let highRefresh = CommandLine.arguments.contains("--high-refresh")
  let injectDrops = CommandLine.arguments.contains("--drops")
  var w: Int { 2420 }
  var h: Int { highRefresh ? 1668 : 1566 }
  var fps: Int { highRefresh ? 120 : 60 }
  var rate: Int { highRefresh ? 55_000_000 : 20_000_000 }
  var submitted = 0, dropped = 0, injected = 0
  lazy var encoder = try! Encoder(
    width: w, height: h, codec: .hevc, bitrate: rate, fps: fps, wideColor: true)
  lazy var decoder = Decoder(
    .hevc, width: w, height: h, nativeVideo: true, fullRange: true, fps: fps)
  lazy var flight = VideoDelivery(fps: fps, rate: rate)
  var server: GlassCore.Link!, client: GlassCore.Link!
  var listener: NWListener!
  var timer: DispatchSourceTimer!
  var clock: Double { ProcessInfo.processInfo.systemUptime }
  var starts = [UInt64: Double]()
  var elapsed = [Double]()
  var images = [CVPixelBuffer]()
  var count = 0, blocked = 0, peak = 0, changes = 0, prior = -1
  var holdUntil = 0.0
  var pending: UInt64?
  let metrics = StageRecorder()
  static func main() {
    let probe = PacingProbe()
    probe.connect()
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fatalError("Timed out") }
    withExtendedLifetime(probe) { RunLoop.main.run() }
  }
  func connect() {
    for luma in [60, 188] {
      var image: CVPixelBuffer?
      precondition(
        CVPixelBufferCreate(
          nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
          [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &image) == 0
      )
      let buffer = image!
      CVPixelBufferLockBaseAddress(buffer, [])
      for p in 0...1 {
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, p)
        memset(
          CVPixelBufferGetBaseAddressOfPlane(buffer, p)!, Int32(p == 0 ? luma : 128),
          bytes * CVPixelBufferGetHeightOfPlane(buffer, p))
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      images.append(buffer)
    }
    let options = NetworkPolicy.parameters(key, nearby: false)
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try! NWListener(using: options)
    listener.newConnectionHandler = { [self] conn in
      server = GlassCore.Link(conn)
      server.timing = metrics
      server.ready = { [self] in
        server.offerMedia { [self] in
          precondition(server.split)
          server.send(
            .stream(
              id, Display(1, "Probe", CGRect(x: 0, y: 0, width: w, height: h)), [], .hevc, w, h,
              false))
          timer = DispatchSource.makeTimerSource(queue: .main)
          timer.schedule(
            deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps),
            leeway: .microseconds(300))
          timer.setEventHandler { [self] in generate() }
          timer.resume()
        }
      }
      server.received = { [self] packet in
        if case .message(.ack(let stream, let n)) = packet, stream == id { flight.ack(n) }
      }
      server.start()
    }
    listener.stateUpdateHandler = { [self] state in
      guard case .ready = state, let port = listener.port else { return }
      client = GlassCore.Link(
        NWConnection(
          host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false)))
      client.received = { [self] packet in
        switch packet {
        case .message(.mediaOffer(let ticket, let port, let secret)):
          client.joinMedia(ticket, port: port, key: secret, route: .lan)
        case .video(let frame):
          try! decoder.decode(frame) { [self] image in
            precondition(image != nil)
            DispatchQueue.main.async { [self] in receive(frame, image!) }
          }
        default: break
        }
      }
      client.start()
    }
    listener.start(queue: .main)
  }
  func generate() {
    count += 1
    if count == 2 * fps + 1 || count == 4 * fps + 1 {
      holdUntil = clock + (count == 2 * fps + 1 ? 0.100 : 0.430)
    }
    if count.isMultiple(of: fps) {
      server.sampleTransport()
      _ = metrics.drain()
    }
    guard let n = flight.submit() else {
      blocked += 1
      return
    }
    peak = max(peak, flight.count)
    // Mimic a missing output before encoding. Never remove a real reference.
    if injectDrops && (n == 1 || n == 50 || n == 51 || n == 200) {
      injected += 1
      flight.dropped(n)
      return
    }
    let start = clock
    submitted += 1
    try! encoder.encode(
      images[submitted % 2], stream: id, number: n,
      time: CMTime(value: Int64(count), timescale: Int32(fps))
    ) { [self] frame in
      DispatchQueue.main.async { [self] in
        guard let frame else {
          flight.dropped(n)
          dropped += 1
          finishIfReady()
          return
        }
        let wire = flight.encoded(frame)
        starts[wire.number] = start
        server.write(.video(wire)) { [self] in flight.sent(wire.number) }
      }
    }
    if count >= 7 * fps { timer.cancel() }
  }
  func receive(_ frame: VideoFrame, _ image: CVPixelBuffer) {
    let n = frame.number
    precondition(n == UInt64(elapsed.count + 1))
    elapsed.append(1000 * (clock - starts.removeValue(forKey: n)!))
    CVPixelBufferLockBaseAddress(image, .readOnly)
    let value = Int(CVPixelBufferGetBaseAddressOfPlane(image, 0)!.load(as: UInt8.self))
    CVPixelBufferUnlockBaseAddress(image, .readOnly)
    if abs(prior - value) > 80 { changes += 1 }
    prior = value
    if clock < holdUntil {
      if pending == nil {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, holdUntil - clock)) { [self] in
          if let pending { client.send(.ack(id, pending)) }
          pending = nil
        }
      }
      pending = n
    } else {
      client.send(.ack(id, n))
    }
    finishIfReady()
  }
  func finishIfReady() {
    if count >= 7 * fps && elapsed.count + dropped == submitted {
      guard !elapsed.isEmpty else { exit(1) }
      let sorted = elapsed.sorted()
      print(
        "Timed ticks", count, "decoded", elapsed.count, "changes", changes, "blocked", blocked,
        "peak outstanding", peak, "encoder drops", dropped, "injected", injected)
      print(
        "Encode to decoded ms", "median", sorted[sorted.count / 2], "p95",
        sorted[sorted.count * 95 / 100], "age budget", flight.ageLimit * 1000)
      precondition(
        changes >= elapsed.count - dropped - 1 && elapsed.count > 300 && blocked > 10
          && peak <= (highRefresh ? 16 : 10) && injected == (injectDrops ? 4 : 0))
      exit(0)
    }
  }
}
