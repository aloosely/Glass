import Combine
import Foundation

public struct FileOffer: Codable, Equatable, Identifiable {
  public let id: UUID
  public let name: String
  public let size: Int
  public static let limit = 8 * 1024 * 1024
  public static let chunk = 16 * 1024

  public init(name: String, size: Int) {
    id = UUID()
    self.name = name
    self.size = size
  }
  public var valid: Bool {
    let forbidden = CharacterSet.controlCharacters.union(.illegalCharacters)
      .union(CharacterSet(charactersIn: "/\\:\u{202e}\u{202d}\u{2066}\u{2067}\u{2068}\u{2069}"))
    return (1...Self.limit).contains(size) && (1...180).contains(name.utf8.count)
      && !name.hasPrefix(".") && name.rangeOfCharacter(from: forbidden) == nil
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && ["png", "jpg", "jpeg", "pdf", "txt"].contains(
        (name as NSString).pathExtension.lowercased())
  }
}

public enum FileEvent: Codable {
  case offer(FileOffer)
  case request(UUID, Int)
  case bytes(UUID, Int, Data)
  case received(UUID)
  case cancel(UUID)
}

// In-memory exchange over the authenticated control channel. Only explicit
// acceptance causes a request. Each side can have just one outstanding block.
public final class FileExchange: ObservableObject {
  public enum Phase: Equatable {
    case idle, offered, waiting, sending, receiving, ready
  }
  @Published public private(set) var phase = Phase.idle
  @Published public private(set) var progress = 0.0
  @Published public private(set) var note = ""
  public private(set) var offer: FileOffer?
  public private(set) var session: UUID?
  public var document: Data? { phase == .ready ? bytes : nil }
  private var bytes = Data()
  private var offset = 0
  private var send: ((FileEvent) -> Void)?
  private var timeout: DispatchWorkItem?
  private var lastActivity: TimeInterval = 0
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  public init() {}
  public func attach(_ id: UUID, send: @escaping (FileEvent) -> Void) {
    detach()
    session = id
    self.send = send
  }
  public func detach() {
    send = nil
    session = nil
    clear("")
  }
  private func clear(_ message: String) {
    timeout?.cancel()
    timeout = nil
    offer = nil
    bytes = Data()
    offset = 0
    phase = .idle
    progress = 0
    note = message
  }
  private func schedule() {
    lastActivity = now
    checkActivity(after: 90)
  }
  private func checkActivity(after delay: Double) {
    guard timeout == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.timeout = nil
      if self.now - self.lastActivity >= 90 {
        self.cancel("File offer expired.")
      } else {
        self.checkActivity(after: 90 - (self.now - self.lastActivity))
      }
    }
    timeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }
  public func cancel(_ message: String = "Transfer cancelled.") {
    let id = offer?.id
    clear(message)
    if let id { send?(.cancel(id)) }
  }
  public func start(name: String, data: Data, session id: UUID) {
    guard session == id, phase == .idle else { return }
    let item = FileOffer(name: name, size: data.count)
    guard item.valid else {
      note = "Choose a nonempty PDF, text, PNG or JPEG file up to 8 MiB."
      return
    }
    offer = item
    bytes = data
    phase = .waiting
    note = ""
    schedule()
    send?(.offer(item))
  }
  public func accept() {
    guard phase == .offered, let item = offer else { return }
    phase = .receiving
    schedule()
    send?(.request(item.id, 0))
  }
  public func saved(_ id: UUID) {
    if phase == .ready, offer?.id == id { clear("Saved.") }
  }
  public func receive(_ event: FileEvent, session id: UUID) {
    guard session == id else { return }
    switch event {
    case .offer(let item):
      guard phase == .idle, item.valid else {
        send?(.cancel(item.id))
        return
      }
      offer = item
      phase = .offered
      note = ""
      schedule()
    case .request(let token, let start):
      guard let item = offer, token == item.id else { return }
      guard phase == .waiting || phase == .sending, offset == start, start < item.size
      else {
        cancel("Invalid file request.")
        return
      }
      phase = .sending
      offset = min(start + FileOffer.chunk, item.size)
      let block = bytes.subdata(in: start..<offset)
      progress = Double(offset) / Double(item.size)
      schedule()
      send?(.bytes(token, start, block))
    case .bytes(let token, let start, let block):
      guard let item = offer, token == item.id else { return }
      guard phase == .receiving, start == bytes.count,
        block.count == min(item.size - bytes.count, FileOffer.chunk)
      else {
        cancel("Unexpected file data.")
        return
      }
      bytes.append(block)
      progress = Double(bytes.count) / Double(item.size)
      if bytes.count == item.size {
        timeout?.cancel()
        timeout = nil
        phase = .ready
        send?(.received(token))
      } else {
        schedule()
        send?(.request(token, bytes.count))
      }
    case .received(let token):
      guard phase == .sending, offer?.id == token, offer?.size == offset else { return }
      clear("Delivered. The recipient chooses where to save.")
    case .cancel(let token):
      if offer?.id == token, phase != .ready { clear("The other device cancelled.") }
    }
  }
}
