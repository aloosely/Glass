import Foundation
import GlassCore
import Network

// Connects through usbmuxd to a USB-attached iPad listening on Glass's port.
// Relays ciphertext on a dedicated high-priority queue with TCP_NODELAY.
final class CableBridge {
  var ready: ((NWEndpoint.Port) -> Void)?
  var failed: ((String) -> Void)?
  private let queue = DispatchQueue(label: "glass.cable", qos: .userInteractive)
  private var device: NWConnection?
  private var local: NWConnection?
  private var listener: NWListener?
  private var candidates: [Int] = []
  private var stopped = false
  func start() {
    queue.async { self.request(nil) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
      self?.queue.async {
        if let self, self.local == nil { self.fail("USB connection timed out.") }
      }
    }
  }
  func stop() {
    queue.async {
      self.stopped = true
      self.device?.cancel()
      self.local?.cancel()
      self.listener?.cancel()
      self.device = nil
      self.local = nil
      self.listener = nil
    }
    DispatchQueue.main.async {
      self.ready = nil
      self.failed = nil
    }
  }
  private func fail(_ message: String = "Check the USB cable and tap Wait for USB on iPad.") {
    guard !stopped else { return }
    stopped = true
    device?.cancel()
    local?.cancel()
    listener?.cancel()
    DispatchQueue.main.async { [weak self] in
      let report = self?.failed
      self?.ready = nil
      self?.failed = nil
      report?(message)
    }
  }
  private func tryNextDevice() {
    guard !candidates.isEmpty else {
      fail("Check the USB cable and tap Wait for USB on iPad.")
      return
    }
    let next = candidates.removeFirst()
    request(next)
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
        self.readExact(conn, 16) { bridge, header in
          guard let count = MuxRecord.payloadSize(header) else {
            bridge.fail()
            return
          }
          bridge.readExact(conn, count) { bridge, reply in
            guard
              let fields = try? PropertyListSerialization.propertyList(from: reply, format: nil)
                as? [String: Any]
            else {
              bridge.fail()
              return
            }
            if id == nil {
              let devices = MuxRecord.usbDevices(fields)
              guard !devices.isEmpty else {
                bridge.fail("Connect your paired iPad by USB, then try again.")
                return
              }
              conn.cancel()
              bridge.candidates = devices
              bridge.tryNextDevice()
            } else if fields["Number"] as? Int == 0 {
              bridge.forward(conn)
            } else {
              conn.cancel()
              bridge.tryNextDevice()
            }
          }
        }
      case .waiting, .failed:
        if id != nil && !self.candidates.isEmpty {
          conn.cancel()
          self.tryNextDevice()
        } else {
          self.fail()
        }
      default: break
      }
    }
    conn.start(queue: queue)
  }
  private func readExact(
    _ conn: NWConnection, _ needed: Int, _ collected: Data = Data(),
    then: @escaping (CableBridge, Data) -> Void
  ) {
    let remaining = needed - collected.count
    guard remaining > 0 else {
      then(self, collected)
      return
    }
    conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) {
      [weak self] data, _, complete, error in
      guard let self, !self.stopped, self.device === conn else { return }
      var buffer = collected
      if let data { buffer.append(data) }
      if buffer.count == needed {
        then(self, buffer)
        return
      }
      guard !complete, error == nil, data?.isEmpty == false else {
        self.fail()
        return
      }
      self.readExact(conn, needed, buffer, then: then)
    }
  }
  private func forward(_ remote: NWConnection) {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.disableAckStretching = true
    let p = NWParameters(tls: nil, tcp: tcp)
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    guard let l = try? NWListener(using: p) else {
      fail()
      return
    }
    listener = l
    l.stateUpdateHandler = { [weak self, weak l] state in
      if case .ready = state, let port = l?.port {
        DispatchQueue.main.async { self?.ready?(port) }
      }
      if case .failed = state { self?.fail() }
    }
    l.newConnectionHandler = { [weak self] incoming in
      guard let self, !self.stopped, self.local == nil else {
        incoming.cancel()
        return
      }
      self.local = incoming
      self.listener?.cancel()
      incoming.start(queue: self.queue)
      self.pump(incoming, remote)
      self.pump(remote, incoming)
    }
    l.start(queue: queue)
  }
  private func pump(_ source: NWConnection, _ sink: NWConnection) {
    source.receive(minimumIncompleteLength: 1, maximumLength: 262144) {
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
