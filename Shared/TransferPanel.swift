import SwiftUI
import UniformTypeIdentifiers

private struct ExportedFile: FileDocument {
  static let readableContentTypes: [UTType] = [.pdf, .plainText, .png, .jpeg, .data]
  let bytes: Data
  init(_ bytes: Data) { self.bytes = bytes }
  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    bytes = data
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: bytes)
  }
}

public struct TransferPanel: View {
  @ObservedObject var exchange: FileExchange
  @State private var importing = false
  @State private var exporting = false
  @State private var selection: UUID?
  @State private var exportingID: UUID?
  @State private var issue = ""
  public init(_ exchange: FileExchange) { self.exchange = exchange }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let item = exchange.offer {
        Text(verbatim: item.name).font(.headline).lineLimit(2)
        Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
          .foregroundStyle(.secondary).font(.caption)
        switch exchange.phase {
        case .offered:
          Button("Receive file", systemImage: "arrow.down.doc") { exchange.accept() }
        case .waiting: Text("Waiting for approval…")
        case .sending, .receiving:
          ProgressView(value: exchange.progress)
          Text(exchange.phase == .sending ? "Sending…" : "Receiving…")
        case .ready:
          Button("Save a copy…", systemImage: "square.and.arrow.down") {
            exportingID = item.id
            exporting = true
          }
        case .idle: EmptyView()
        }
        Button(exchange.phase == .ready ? "Discard" : "Cancel", role: .destructive) {
          issue = ""
          exchange.cancel()
        }
      } else {
        Button("Send a file…", systemImage: "doc.badge.arrow.up") {
          issue = ""
          selection = exchange.session
          importing = true
        }
        Text(exchange.note.isEmpty ? "PDF, text, PNG or JPEG · Up to 8 MiB" : exchange.note)
          .font(.caption).foregroundStyle(.secondary)
      }
      if !issue.isEmpty { Text(issue).foregroundStyle(.secondary).font(.caption) }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .plainText, .png, .jpeg]) {
      result in
      guard let id = selection, exchange.session == id, exchange.phase == .idle else { return }
      guard let url = try? result.get() else {
        issue = "Can’t open this file."
        return
      }
      Task {
        let data = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
        guard exchange.session == id, exchange.phase == .idle else { return }
        guard let data else {
          issue = "Use a local file up to 8 MiB."
          return
        }
        exchange.start(name: url.lastPathComponent, data: data, session: id)
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exchange.document.map(ExportedFile.init),
      contentType: UTType(
        filenameExtension: ((exchange.offer?.name ?? "") as NSString).pathExtension) ?? .data,
      defaultFilename: exchange.offer?.name
    ) { result in
      guard let id = exportingID, id == exchange.offer?.id else { return }
      if case .success = result {
        issue = ""
        exchange.saved(id)
      } else if case .failure(let error) = result,
        (error as NSError).domain == NSCocoaErrorDomain,
        (error as NSError).code == CocoaError.userCancelled.rawValue
      {
        issue = ""
      } else {
        issue = "Couldn’t save. You can try again."
      }
    }
  }

  nonisolated private static func read(_ url: URL) -> Data? {
    guard url.isFileURL else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard
      let info = try? url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ]),
      info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
      FileOffer(name: url.lastPathComponent, size: size).valid,
      let file = try? FileHandle(forReadingFrom: url)
    else { return nil }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: FileOffer.limit + 1), data.count == size else {
      return nil
    }
    return data
  }
}
