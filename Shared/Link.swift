import CryptoKit
import Foundation
import Network
import Security

public enum NetworkPolicy {
  public static let service = "_glasspad._tcp"
  public static func parameters(_ secret: Data, nearby: Bool = true) -> NWParameters {
    precondition(secret.count == 32)
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
    // TLS_PSK_WITH_AES_128_GCM_SHA256 (RFC 5487).
    sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00a8)!)
    sec_protocol_options_add_pre_shared_key(
      options, secret.withUnsafeBytes { DispatchData(bytes: $0) as dispatch_data_t },
      Data("Glass-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) as dispatch_data_t })
    // Never accept certificate-based fallback on a PSK connection.
    sec_protocol_options_set_verify_block(options, { _, _, complete in complete(false) }, .global())
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.disableAckStretching = true
    let p = NWParameters(tls: tls, tcp: tcp)
    p.serviceClass = .responsiveData
    p.includePeerToPeer = nearby
    p.prohibitedInterfaceTypes = [.cellular]
    return p
  }
  public static func key() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
  public static func bootstrap(_ code: String) -> Data? {
    let raw = code.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    guard raw.utf8.count == 32, raw.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
    return Data(SHA256.hash(data: Data(("Glass pair v1 " + raw).utf8)))
  }
}

public enum Vault {
  private static func query(_ name: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.brianchen.glass.v1", kSecAttrAccount as String: name,
    ]
  }
  public static func read(_ name: String) throws -> Data? {
    var q = query(name)
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
      throw Packet.Failure.invalid
    }
    return data
  }
  public static func save(_ data: Data, as name: String) throws {
    guard data.count == 32 else { throw Packet.Failure.invalid }
    var q = query(name)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    q[kSecValueData as String] = data
    guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Packet.Failure.invalid }
  }
  public static func remove(_ name: String) throws {
    let s = SecItemDelete(query(name) as CFDictionary)
    guard s == errSecSuccess || s == errSecItemNotFound else { throw Packet.Failure.invalid }
  }
}

// Link is owned by the main queue. Network.framework and packet assembly run
// on a private serial queue so the first keyframe can arrive during UI setup.
// Deliver callbacks in wire order, with bounded read-ahead for slow consumers.
public final class Link {
  public var timing: StageRecorder?
  public var diagnosticPath: DiagnosticPath {
    if connection.currentPath?.usesInterfaceType(.wiredEthernet) == true { return .ethernet }
    if connection.currentPath?.usesInterfaceType(.wifi) == true { return .wifi }
    return .local
  }
  public var ready: () -> Void = {}
  public var received: (Packet) -> Void = { _ in }
  public var closed: () -> Void = {}
  public var path: String {
    guard let p = connection.currentPath else { return "Unknown path" }
    if p.usesInterfaceType(.wifi) { return "Wi-Fi" }
    if p.usesInterfaceType(.wiredEthernet) { return "Ethernet" }
    return "Local network"
  }
  private var side: Link?
  private var listener: NWListener?
  private var establishing: (() -> Void)?
  private var clientPending = false
  public private(set) var split = false
  private let connection: NWConnection
  private let reader = DispatchQueue(label: "glass.receive", qos: .userInteractive)
  // Access these three properties only on reader.
  private var lastFrame: (UUID, UInt64, Double)?
  private var bodyStart = 0.0
  private func spacing(_ packet: Packet, at time: Double, processing: Double) {
    guard case .video(let f) = packet else { return }
    let n = f.number
    let bytes = f.bytes.count
    let gap = lastFrame.map { $0.0 == f.stream && $0.1 &+ 1 == n ? time - $0.2 : 0 } ?? 0
    lastFrame = (f.stream, n, time)
    DispatchQueue.main.async { [weak self] in
      self?.timing?.frame(n, gap: gap, bytes: bytes, processing: processing)
    }
  }
  private var stopped = false
  private var deliveries = 0
  private var queuedBytes = 0
  private var atCapacity: Bool { deliveries >= 8 || queuedBytes >= Packet.limit }

  private var transfer: NWConnection.PendingDataTransferReport?
  private var collecting = false
  // Rotate in the background. The next diagnostic interval picks up each
  // completed report with its own end timestamp, without blocking input.
  public func sampleTransport() {
    rotateReport(media: false)
    if split { side?.rotateReport(media: true) }
  }
  private func rotateReport(media: Bool) {
    guard !finished, !collecting, let timing else { return }
    let prior = transfer
    transfer = connection.startDataTransferReport()
    guard let prior else { return }
    collecting = true
    prior.collect(queue: reader) { [weak self] report in
      let p = report.aggregatePathReport
      func us(_ seconds: Double) -> Int {
        seconds.isFinite && seconds > 0 ? Int(min(60, seconds) * 1e6) : 0
      }
      let sample = TransportSample(
        sentPackets: p.sentIPPacketCount,
        receivedPackets: p.receivedIPPacketCount, sentBytes: p.sentTransportByteCount,
        resentBytes: p.retransmittedTransportByteCount,
        duplicateBytes: p.receivedTransportDuplicateByteCount,
        reorderedBytes: p.receivedTransportOutOfOrderByteCount,
        elapsedMS: us(report.duration) / 1000, minimumUS: us(p.transportMinimumRTT),
        smoothedUS: us(p.transportSmoothedRTT), varianceUS: us(p.transportRTTVariance),
        endMS: Int64(Date().timeIntervalSince1970 * 1000))
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.finished else { return }
        self.collecting = false
        if media { timing.detail.mediaTCP = sample } else { timing.detail.controlTCP = sample }
      }
    }
  }

  private var finished = false
  private var pending = 0
  public init(_ c: NWConnection) { connection = c }
  public func start() {
    connection.stateUpdateHandler = { [weak self] state in
      guard let self, !self.stopped else { return }
      switch state {
      case .ready:
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.finished else { return }
          if self.timing != nil { self.transfer = self.connection.startDataTransferReport() }
          self.ready()
        }
        self.read(4, header: true)
      case .failed, .waiting, .cancelled: self.stopReading()
      default: break
      }
    }
    connection.start(queue: reader)
  }
  public func close() {
    guard !finished else { return }
    finished = true
    establishing = nil
    transfer = nil
    listener?.cancel()
    listener = nil
    detachSide()
    reader.async { [weak self] in self?.stopped = true }
    connection.cancel()
    closed()
    ready = {}
    received = { _ in }
    closed = {}
  }
  public func sendSound(_ frame: SoundFrame) {
    if (split ? side?.pending ?? 6 : pending) < 6 { write(.sound(frame)) }
  }
  public func send(_ m: Message) { write(.message(m)) }
  public func sendReport(_ id: UUID, _ sample: PerformanceSample, viaMedia: Bool) {
    // Never queue diagnostics behind a pending file transfer.
    let output = viaMedia && split ? (side ?? self) : self
    guard output.pending < 2 else { return }
    output.send(.performance(id, sample))
  }
  public func write(_ packet: Packet, completion: (() -> Void)? = nil) {
    guard !finished else { return }
    if split, let side, packet.onMediaConnection {
      side.write(packet, completion: completion)
      return
    }
    guard pending < 128 else {
      close()
      return
    }
    pending += 1
    if let timing { timing.detail.maxPending = max(timing.detail.maxPending, pending) }
    let queued = ProcessInfo.processInfo.systemUptime
    let media = packet.onMediaConnection
    // Framing a large sync frame or file block must not block the UI.
    reader.async { [weak self] in
      guard let self, !self.stopped else { return }
      guard let d = try? packet.encoded() else {
        self.stopReading()
        return
      }
      let sent = ProcessInfo.processInfo.systemUptime
      self.spacing(packet, at: sent, processing: sent - queued)
      self.connection.send(
        content: d,
        completion: .contentProcessed { [weak self] error in
          let processed = ProcessInfo.processInfo.systemUptime
          DispatchQueue.main.async {
            guard let self, !self.finished else { return }
            self.timing?.record(media ? .mediaDispatch : .controlDispatch, sent - queued)
            self.timing?.record(media ? .mediaWrite : .controlWrite, processed - sent)
            self.timing?.record(
              media ? .mediaCompletion : .controlCompletion,
              ProcessInfo.processInfo.systemUptime - processed)
            self.pending -= 1
            if error != nil { self.close() } else { completion?() }
          }
        })
    }
  }
  private func stopReading() {
    guard !stopped else { return }
    stopped = true
    DispatchQueue.main.async { [weak self] in self?.close() }
  }

  private func read(_ n: Int, header: Bool) {
    guard !stopped else { return }
    connection.receive(minimumIncompleteLength: n, maximumLength: n) {
      [weak self] data, _, _, error in
      guard let self, !self.stopped else { return }
      guard error == nil, let data, data.count == n else {
        self.stopReading()
        return
      }
      if header {
        let length = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        guard (2...Packet.limit).contains(length) else {
          self.stopReading()
          return
        }
        self.bodyStart = ProcessInfo.processInfo.systemUptime
        self.read(length, header: false)
      } else if let packet = try? Packet.decode(data) {
        self.deliveries += 1
        self.queuedBytes += n
        let parsed = ProcessInfo.processInfo.systemUptime
        self.spacing(packet, at: parsed, processing: parsed - self.bodyStart)
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.finished else { return }
          self.timing?.record(
            packet.onMediaConnection ? .mediaDelivery : .controlDelivery,
            ProcessInfo.processInfo.systemUptime - parsed)
          if self.clientPending, case .message(.stream) = packet {
            // The host timed out before binding. It chose one connection.
            self.detachSide()
          }
          self.received(packet)
          self.reader.async {
            let resume = self.atCapacity
            self.deliveries -= 1
            self.queuedBytes -= n
            if resume && !self.atCapacity { self.read(4, header: true) }
          }
        }
        if !self.atCapacity { self.read(4, header: true) }
      } else {
        self.stopReading()
      }
    }
  }
  deinit {
    listener?.cancel()
    connection.cancel()
  }
}

extension Packet {
  // The stream announcement stays ordered with its first keyframe.
  var onMediaConnection: Bool {
    switch self {
    case .video, .sound, .message(.stream), .message(.file): return true
    default: return false
    }
  }
}

extension Link {
  // Only called after the normal pairing and authenticated hello. The random
  // per-connection TLS credential is delivered over that encrypted channel,
  // never advertised in Bonjour, persisted, or reused after reconnect.
  public func offerMedia(timeout: Double = 1.6, start: @escaping () -> Void) {
    guard !finished, establishing == nil, side == nil else { return }
    let secret = NetworkPolicy.key()
    let ticket = UUID()
    let params = NetworkPolicy.parameters(secret)
    params.serviceClass = .interactiveVideo
    establishing = start
    guard let server = try? NWListener(using: params) else {
      finishOffer(false)
      return
    }
    listener = server
    server.stateUpdateHandler = { [weak self, weak server] state in
      guard let self, let server, self.listener === server else { return }
      switch state {
      case .ready:
        guard let port = server.port else {
          self.finishOffer(false)
          return
        }
        self.send(.mediaOffer(ticket, port.rawValue, secret))
      case .failed, .waiting: self.finishOffer(false)
      default: break
      }
    }
    server.newConnectionHandler = { [weak self, weak server] connection in
      guard let self, let server, self.listener === server, self.side == nil else {
        connection.cancel()
        return
      }
      let child = Link(connection)
      child.timing = self.timing
      self.side = child
      child.received = { [weak self, weak child] packet in
        guard let self, let child, self.side === child else { return }
        if !self.split {
          guard case .message(.mediaBind(let id)) = packet, id == ticket else {
            self.finishOffer(false)
            return
          }
          self.finishOffer(true)
        } else if case .message(.performance) = packet {
          self.received(packet)
        } else if case .message(.file) = packet {
          self.received(packet)
        } else {
          self.close()
        }
      }
      child.closed = { [weak self, weak child] in
        guard let self, let child, self.side === child else { return }
        if self.split { self.close() } else { self.finishOffer(false) }
      }
      child.start()
    }
    server.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak server] in
      guard let self, let server, self.listener === server else { return }
      self.finishOffer(false)
    }
  }

  private func finishOffer(_ success: Bool) {
    guard let start = establishing, !finished else { return }
    establishing = nil
    listener?.cancel()
    listener = nil
    split = success
    if !success { detachSide() }
    start()
  }

  public func joinMedia(_ ticket: UUID, port: UInt16, key: Data, route: Route, widen: Bool = false)
  {
    guard !finished, side == nil, key.count == 32, port > 0,
      let port = NWEndpoint.Port(rawValue: port),
      case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint
    else { return }
    let params = NetworkPolicy.parameters(key)
    route.apply(to: params, widen: widen)
    params.serviceClass = .interactiveVideo
    let child = Link(NWConnection(host: host, port: port, using: params))
    child.timing = timing
    side = child
    clientPending = true
    child.ready = { [weak child] in child?.send(.mediaBind(ticket)) }
    child.received = { [weak self, weak child] packet in
      guard let self, let child, self.side === child else { return }
      guard packet.onMediaConnection else {
        self.close()
        return
      }
      if self.clientPending {
        guard case .message(.stream) = packet else { return }
        self.clientPending = false
        self.split = true
      }
      self.received(packet)
    }
    child.closed = { [weak self, weak child] in
      guard let self, let child, self.side === child else { return }
      if self.split { self.close() } else { self.detachSide() }
    }
    child.start()
  }

  private func detachSide() {
    let old = side
    side = nil
    split = false
    clientPending = false
    old?.close()
  }
}
