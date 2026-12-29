import Foundation
import Network

// Pair normally first. In cable mode the iPad accepts one loopback TLS client.
// The Mac forwards that session through the local device multiplexing service.
public enum Cable {
  public static let port: UInt16 = 49371

  public static func listener(key: Data, on localPort: NWEndpoint.Port? = nil) throws -> NWListener {
    let params = NetworkPolicy.parameters(key, nearby: false)
    params.requiredLocalEndpoint = .hostPort(
      host: "127.0.0.1", port: localPort ?? NWEndpoint.Port(rawValue: port)!)
    return try NWListener(using: params)
  }
}

#if os(macOS)
  public enum MuxRecord {
    public static func request(device: Int? = nil) throws -> Data {
      var fields: [String: Any] = [
        "ClientVersionString": "Glass", "ProgName": "Glass Host",
        "kLibUSBMuxVersion": 3, "MessageType": device == nil ? "ListDevices" : "Connect",
      ]
      if let device {
        fields["DeviceID"] = device
        fields["PortNumber"] = Int(Cable.port.bigEndian)
      }
      let body = try PropertyListSerialization.data(
        fromPropertyList: fields, format: .xml, options: 0)
      var data = Data()
      for word: UInt32 in [UInt32(body.count + 16), 1, 8, 1] {
        var n = word.littleEndian
        withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
      }
      data.append(body)
      return data
    }
    public static func payloadSize(_ header: Data) -> Int? {
      guard header.count == 16 else { return nil }
      let words = header.withUnsafeBytes { raw in
        (0..<4).map {
          UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self))
        }
      }
      guard (17...1_048_576).contains(words[0]), words[1...] == [1, 8, 1] else { return nil }
      return Int(words[0]) - 16
    }
    public static func usbDevices(_ reply: [String: Any]) -> [Int] {
      (reply["DeviceList"] as? [[String: Any]] ?? []).compactMap { record -> Int? in
        guard let info = record["Properties"] as? [String: Any],
          info["ConnectionType"] as? String == "USB",
          let id = record["DeviceID"] as? Int, id > 0
        else { return nil }
        return id
      }
    }
    public static func singleDevice(_ reply: [String: Any]) -> Int? {
      let devices = usbDevices(reply)
      return devices.count == 1 ? devices[0] : nil
    }
  }
#endif
