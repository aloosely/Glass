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
    let p = NWParameters(tls: tls, tcp: tcp)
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
  public var ready: () -> Void = {}
  public var received: (Packet) -> Void = { _ in }
  public var closed: () -> Void = {}
  public var path: String {
    guard let p = connection.currentPath else { return "Unknown path" }
    if p.usesInterfaceType(.wifi) { return "Wi-Fi" }
    if p.usesInterfaceType(.wiredEthernet) { return "Ethernet" }
    return "Local network"
  }
  private let connection: NWConnection
  private let reader = DispatchQueue(label: "glass.receive", qos: .userInitiated)
  // Access these three properties only on reader.
  private var stopped = false
  private var deliveries = 0
  private var queuedBytes = 0
  private var atCapacity: Bool { deliveries >= 8 || queuedBytes >= Packet.limit }

  private var finished = false
  private var pending = 0
  public init(_ c: NWConnection) { connection = c }
  public func start() {
    connection.stateUpdateHandler = { [weak self] state in
      guard let self, !self.stopped else { return }
      switch state {
      case .ready:
        DispatchQueue.main.async { [weak self] in self?.ready() }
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
    reader.async { [weak self] in self?.stopped = true }
    connection.cancel()
    closed()
    ready = {}
    received = { _ in }
    closed = {}
  }
  public func sendSound(_ frame: SoundFrame) { if pending < 6 { write(.sound(frame)) } }
  public func send(_ m: Message) { write(.message(m)) }
  public func write(_ packet: Packet, completion: (() -> Void)? = nil) {
    guard !finished else { return }
    guard pending < 128, let d = try? packet.encoded() else {
      close()
      return
    }
    pending += 1
    connection.send(
      content: d,
      completion: .contentProcessed { [weak self] error in
        DispatchQueue.main.async {
          guard let self, !self.finished else { return }
          self.pending -= 1
          if error != nil { self.close() } else { completion?() }
        }
      })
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
        self.read(length, header: false)
      } else if let packet = try? Packet.decode(data) {
        self.deliveries += 1
        self.queuedBytes += n
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.finished else { return }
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
  deinit { connection.cancel() }
}
