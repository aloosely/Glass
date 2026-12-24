import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import GlassCore

// In-memory loss experiment. This never opens a network socket or captures
// a display. Only tests the dependency cost of losing one sealed fragment.
// The simulated receiver knows which frame starts a fresh encoder session.
@main enum DeliveryTrial {
  static func main() throws {
    for (w, h, rate) in [(1920, 1242, 11_000_000), (2420, 1566, 20_000_000)] {
      try trial(w, h, rate)
    }
  }
  static func trial(_ w: Int, _ h: Int, _ rate: Int) throws {
    let key = SymmetricKey(size: .bits256)
    let id = UUID()
    func makeEncoder() throws -> Encoder {
      try Encoder(width: w, height: h, codec: .hevc, bitrate: rate, wideColor: true)
    }
    var encoder = try makeEncoder()
    var decoder = Decoder(.hevc, width: w, height: h, nativeVideo: true)
    var images = [CVPixelBuffer]()
    for step in 0..<8 {
      var image: CVPixelBuffer?
      precondition(
        CVPixelBufferCreate(
          nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
          [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &image) == 0
      )
      let f = image!
      CVPixelBufferLockBaseAddress(f, [])
      let y = CVPixelBufferGetBaseAddressOfPlane(f, 0)!.assumingMemoryBound(to: UInt8.self)
      for row in 0..<h {
        for x in 0..<w {
          let line = row + step * 5
          y[row * CVPixelBufferGetBytesPerRowOfPlane(f, 0) + x] =
            line % 23 < 13 && x % 13 < 6 && x % 300 < 240 && (line / 23 + x / 300) % 4 != 1
            ? 38 : 222
        }
      }
      memset(
        CVPixelBufferGetBaseAddressOfPlane(f, 1)!, 128,
        CVPixelBufferGetBytesPerRowOfPlane(f, 1) * h / 2)
      CVPixelBufferUnlockBaseAddress(f, [])
      images.append(f)
    }
    var times = [Double]()
    var fragments = 0
    var good = 0
    var skipped = 0
    var waiting = false
    let start = ProcessInfo.processInfo.systemUptime
    for i in 0..<120 {
      let delay = start + Double(i) / 60 - ProcessInfo.processInfo.systemUptime
      if delay > 0 { Thread.sleep(forTimeInterval: delay) }
      // Simulate a recovery request that takes six frame intervals to reach
      // a fresh sync frame. Never decode an incomplete reference chain.
      if i == 66 {
        encoder = try makeEncoder()
        decoder = Decoder(.hevc, width: w, height: h, nativeVideo: true)
        waiting = false
      }
      let semaphore = DispatchSemaphore(value: 0)
      var output: VideoFrame?
      var duration = 0.0
      let begin = ProcessInfo.processInfo.systemUptime
      try encoder.encode(
        images[i % 8], stream: id, number: UInt64(i + 1),
        time: CMTime(value: Int64(i), timescale: 60)
      ) { f in
        duration = (ProcessInfo.processInfo.systemUptime - begin) * 1000
        output = f
        semaphore.signal()
      }
      precondition(semaphore.wait(timeout: .now() + 2) == .success)
      guard let output else { fatalError("Synthetic encoder failed") }
      if i >= 15 && i != 66 { times.append(duration) }
      let packet = try Packet.video(output).encoded()
      var rebuilt = Data()
      for offset in stride(from: 0, to: packet.count, by: 1150) {
        let chunk = packet[offset..<min(offset + 1150, packet.count)]
        let box = try AES.GCM.seal(chunk, using: key)
        fragments += 1
        if i == 60 && offset == 0 {
          waiting = true
          continue
        }
        rebuilt.append(try AES.GCM.open(box, using: key))
      }
      if waiting {
        skipped += 1
        continue
      }
      precondition(rebuilt == packet)
      guard case .video(let frame) = try Packet.decode(rebuilt.dropFirst(4)) else { fatalError() }
      try decoder.decode(frame) { image in
        precondition(image != nil)
        good += 1
      }
    }
    times.sort()
    precondition(good == 114 && skipped == 6)
    print(
      w, h, "encode median / p95 ms", times[times.count / 2], times[(times.count * 95 - 1) / 100],
      "sealed fragments", fragments, "decoded", good, "skipped", skipped)
  }
}
