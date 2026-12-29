import Foundation
import GlassCore
import Network

// Use only the local test fixture and a disposable key. No device discovery.
let key = NetworkPolicy.key()
let listening = try Cable.listener(key: key, on: .any)
let bridge = CableBridge()
let bytes = Data(repeating: 37, count: 1_048_593)
let stream = UUID()
var client: GlassCore.Link?
var host: GlassCore.Link?
listening.newConnectionHandler = { connection in
  let endpoint = GlassCore.Link(connection)
  client = endpoint
  endpoint.ready = { endpoint.send(.tick(9)) }
  endpoint.received = { packet in
    guard case .video(let frame) = packet, frame.stream == stream, frame.bytes == bytes else {
      exit(3)
    }
    endpoint.send(.ack(stream, frame.number))
  }
  endpoint.start()
}
listening.stateUpdateHandler = { state in
  if case .ready = state, let port = listening.port {
    // The simulated USB daemon maps the device's fixed port to this test's listener.
    do { try String(port.rawValue).write(toFile: "port", atomically: true, encoding: .utf8) }
    catch { exit(5) }
    bridge.start()
  }
  if case .failed(let error) = state {
    print(error)
    exit(4)
  }
}
bridge.ready = { port in
  let endpoint = GlassCore.Link(
    NWConnection(host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false))
  )
  host = endpoint
  endpoint.received = { packet in
    switch packet {
    case .message(.tick(9)): endpoint.write(.video(VideoFrame(stream, 1, [], bytes)))
    case .message(.ack(let id, 1)) where id == stream:
      print("PASS · USB protocol fixture, TLS, 1 MiB + 17 bytes and return acknowledgement")
      bridge.stop()
      exit(0)
    default: exit(6)
    }
  }
  endpoint.start()
}
bridge.failed = {
  print($0)
  exit(7)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(8) }
listening.start(queue: .main)
RunLoop.main.run()
