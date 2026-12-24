import Foundation
import GlassCore
import Network

// One short-lived connection, restricted to one USB device and Glass's port.
// Relay ciphertext without interpreting it. Each direction waits for the
// previous write to complete before reading the next block.
final class CableBridge {
  var ready: ((NWEndpoint.Port) -> Void)?
  var failed: ((String) -> Void)?
  private var device: NWConnection?
  private var local: NWConnection?
  private var listener: NWListener?
  private var stopped = false
  func start() {
    request(nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
      if let self, self.local == nil { self.fail("USB connection timed out.") }
    }
  }
  func stop() {
    stopped = true
    device?.cancel()
    local?.cancel()
    listener?.cancel()
    ready = nil
    failed = nil
  }
  private func fail(_ message: String = "Check the USB cable and tap Wait for USB on iPad.") {
    guard !stopped else { return }
    let report = failed
    stop()
    report?(message)
  }
  private func request(_ id: Int?) {
    let conn = NWConnection(to: .unix(path: "/var/run/usbmuxd"), using: .tcp)
    device = conn
    conn.stateUpdateHandler = { [weak self, weak conn] state in
      guard let self, let conn, self.device === conn, !self.stopped else { return }
      switch state {
      case .ready:
        guard let message = try? MuxRecord.request(device: id) else {
          self.fail()
          return
        }
        conn.send(
          content: message,
          completion: .contentProcessed { [weak self] error in
            if error != nil { self?.fail() }
          })
        self.readReply(conn, Data()) { bridge, reply in
          guard
            let fields = try? PropertyListSerialization.propertyList(from: reply, format: nil)
              as? [String: Any]
          else {
            bridge.fail()
            return
          }
          if id == nil {
            guard let device = MuxRecord.singleDevice(fields) else {
              bridge.fail("Connect just the paired iPad by USB, then try again.")
              return
            }
            conn.cancel()
            bridge.request(device)
          } else if fields["Number"] as? Int == 0 {
            bridge.forward(conn)
          } else {
            bridge.fail()
          }
        }
      case .waiting, .failed: self.fail()
      default: break
      }
    }
    conn.start(queue: .main)
  }
  // A short-lived listing socket may close immediately after sending its
  // response. Read the header and body together whenever they are available.
  private func readReply(
    _ conn: NWConnection, _ prefix: Data,
    then: @escaping (CableBridge, Data) -> Void
  ) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576 - prefix.count) {
      [weak self] data, _, complete, error in
      guard let self, !self.stopped, self.device === conn else { return }
      var response = prefix
      if let data { response.append(data) }
      if response.count >= 16 {
        guard let count = MuxRecord.payloadSize(response.prefix(16)), response.count <= count + 16
        else {
          self.fail()
          return
        }
        if response.count == count + 16 {
          then(self, Data(response.dropFirst(16)))
          return
        }
      }
      guard !complete, error == nil, data?.isEmpty == false else {
        self.fail()
        return
      }
      self.readReply(conn, response, then: then)
    }
  }
  private func forward(_ remote: NWConnection) {
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    guard let l = try? NWListener(using: p) else {
      fail()
      return
    }
    listener = l
    l.stateUpdateHandler = { [weak self, weak l] state in
      if case .ready = state, let port = l?.port { self?.ready?(port) }
      if case .failed = state { self?.fail() }
    }
    l.newConnectionHandler = { [weak self] incoming in
      guard let self, !self.stopped, self.local == nil else {
        incoming.cancel()
        return
      }
      self.local = incoming
      self.listener?.cancel()
      incoming.start(queue: .main)
      self.pump(incoming, remote)
      self.pump(remote, incoming)
    }
    l.start(queue: .main)
  }
  private func pump(_ source: NWConnection, _ sink: NWConnection) {
    source.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self] data, _, _, error in
      guard let self, !self.stopped else { return }
      guard error == nil, let data, !data.isEmpty else {
        self.fail("USB connection ended.")
        return
      }
      sink.send(
        content: data,
        completion: .contentProcessed { [weak self] error in
          guard let self, !self.stopped else { return }
          if error == nil { self.pump(source, sink) } else { self.fail("USB connection ended.") }
        })
    }
  }
}
