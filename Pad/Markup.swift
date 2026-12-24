import PencilKit
import SwiftUI

struct Markup: View {
  let image: UIImage
  let done: () -> Void
  @State private var canvas = PKCanvasView()
  @State private var exported: UIImage?
  @State private var selected = 0
  @State private var previous = 0
  private let tools: [PKTool] = [
    PKInkingTool(.pen, color: .systemRed, width: 4),
    PKInkingTool(.marker, color: .systemYellow, width: 25),
    PKInkingTool(.fountainPen, color: .systemBlue, width: 8),
    PKEraserTool(.vector),
  ]
  private let names = ["Pen", "Highlight", "Fountain pen", "Erase"]
  private let icons = ["pencil.tip", "highlighter", "fountainpen.tip", "eraser"]
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      GeometryReader { geo in
        let scale = min(geo.size.width / image.size.width, geo.size.height / image.size.height)
        ZStack {
          Image(uiImage: image)
          Ink(canvas: canvas, tool: tools[selected])
        }.frame(width: image.size.width, height: image.size.height)
          .scaleEffect(scale).position(x: geo.size.width / 2, y: geo.size.height / 2)
      }.ignoresSafeArea()
    }
    .overlay(alignment: .bottom) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(0..<4, id: \.self) { index in
            Button {
              previous = selected
              selected = index
            } label: {
              Image(systemName: icons[index]).frame(width: 42, height: 44)
            }.accessibilityLabel(names[index]).foregroundStyle(
              index == selected ? Color.accentColor : .primary)
          }
          Divider().frame(height: 24)
          Button("Undo", systemImage: "arrow.uturn.backward") { canvas.undoManager?.undo() }
            .labelStyle(.iconOnly).frame(width: 44, height: 44)
          Button("Export", systemImage: "square.and.arrow.up") { export() }.labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
          Button("Done", action: done).bold().padding(.horizontal, 10)
        }.padding(7)
      }.scrollBounceBehavior(.basedOnSize).frame(maxWidth: 410).glassEffect().padding()
    }
    .sheet(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } })) {
      if let exported { Share(image: exported) }
    }
    .onPencilDoubleTap { _ in
      switch UIPencilInteraction.preferredTapAction {
      case .switchEraser:
        if selected == 3 {
          selected = previous
        } else {
          previous = selected
          selected = 3
        }
      case .switchPrevious:
        let old = selected
        selected = previous
        previous = old
      default: break
      }
    }
  }
  private func export() {
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    format.opaque = true
    let rect = CGRect(origin: .zero, size: image.size)
    exported = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
      image.draw(in: rect)
      canvas.drawing.image(from: rect, scale: image.scale).draw(in: rect)
    }
  }
}
private struct Ink: UIViewRepresentable {
  let canvas: PKCanvasView
  let tool: PKTool
  func makeUIView(context: Context) -> PKCanvasView {
    canvas.isOpaque = false
    canvas.backgroundColor = .clear
    canvas.drawingPolicy = .anyInput
    canvas.isScrollEnabled = false
    return canvas
  }
  func updateUIView(_ view: PKCanvasView, context: Context) { view.tool = tool }
}
private struct Share: UIViewControllerRepresentable {
  let image: UIImage
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [image], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
