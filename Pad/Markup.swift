import PencilKit
import SwiftUI

private final class CanvasHolder: ObservableObject {
  let canvas = PKCanvasView()
}

struct Markup: View {
  let image: UIImage
  let done: () -> Void
  @StateObject private var holder = CanvasHolder()
  private var canvas: PKCanvasView { holder.canvas }
  @State private var exported: UIImage?
  @State private var zoomScale: CGFloat = 1
  @State private var lastZoom: CGFloat = 1
  @State private var selected = 0
  @State private var previous = 0
  @State private var confirmDiscard = false
  @AppStorage("inkPencilOnly") private var pencilOnly = false
  @State private var colors: [Color] = [.red, .yellow, .blue]
  @State private var widths: [Double] = [4, 25, 8]
  private var inkIndex: Int { min(2, selected) }
  private var tool: PKTool {
    if selected == 3 { return PKEraserTool(.vector) }
    let kinds: [PKInkingTool.InkType] = [.pen, .marker, .fountainPen]
    return PKInkingTool(
      kinds[inkIndex], color: UIColor(colors[inkIndex]), width: CGFloat(widths[inkIndex]))
  }
  private let names = ["Pen", "Highlight", "Fountain pen", "Erase"]
  private let icons = ["pencil.tip", "highlighter", "fountainpen.tip", "eraser"]
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      GeometryReader { geo in
        let safeW = max(1, image.size.width)
        let safeH = max(1, image.size.height)
        let scale = min(geo.size.width / safeW, geo.size.height / safeH)
        ZStack {
          Image(uiImage: image)
          Ink(canvas: canvas, tool: tool, pencilOnly: pencilOnly)
        }.frame(width: safeW, height: safeH)
          .scaleEffect(scale * zoomScale)
          .position(x: geo.size.width / 2, y: geo.size.height / 2)
          .gesture(
            MagnifyGesture()
              .onChanged { value in
                zoomScale = min(5, max(1, lastZoom * value.magnification))
              }
              .onEnded { _ in lastZoom = zoomScale }
          )
      }.ignoresSafeArea()
    }
    .overlay(alignment: .bottom) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(0..<4, id: \.self) { index in
            Button {
              if selected != index {
                previous = selected
                selected = index
              }
            } label: {
              Image(systemName: icons[index]).frame(width: 42, height: 44)
            }.accessibilityLabel(names[index]).foregroundStyle(
              index == selected ? Color.accentColor : .primary)
          }
          if selected != 3 {
            ColorPicker("Ink color", selection: $colors[inkIndex], supportsOpacity: false)
              .labelsHidden().frame(width: 44, height: 44)
            Menu {
              let index = inkIndex
              let sizes: [Double] = index == 1 ? [12, 25, 40] : [2, 4, 8, 12]
              Picker("Line width", selection: $widths[index]) {
                ForEach(sizes, id: \.self) { width in
                  Text("\(Int(width)) pt").tag(width)
                }
              }
            } label: {
              Image(systemName: "lineweight").frame(width: 44, height: 44)
            }.accessibilityLabel("Line width")
          }
          Divider().frame(height: 24)
          Button("Undo", systemImage: "arrow.uturn.backward") { canvas.undoManager?.undo() }
            .labelStyle(.iconOnly).frame(width: 44, height: 44)
          Button("Redo", systemImage: "arrow.uturn.forward") { canvas.undoManager?.redo() }
            .labelStyle(.iconOnly).frame(width: 44, height: 44)
          Button {
            pencilOnly.toggle()
          } label: {
            Image(systemName: pencilOnly ? "applepencil" : "hand.draw").frame(width: 44, height: 44)
          }.accessibilityLabel("Draw with Pencil only").accessibilityValue(
            pencilOnly ? "On" : "Off")
          Button("Export", systemImage: "square.and.arrow.up") { export() }.labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
          Button("Done") {
            if canvas.drawing.strokes.isEmpty { done() } else { confirmDiscard = true }
          }.confirmationDialog(
            "Close this markup? Only exported copies will be kept.", isPresented: $confirmDiscard,
            titleVisibility: .visible
          ) {
            Button("Close markup", role: .destructive, action: done)
            Button("Keep editing", role: .cancel) {}
          }.bold().padding(.horizontal, 10)
        }.padding(7)
      }.scrollBounceBehavior(.basedOnSize).frame(maxWidth: 650).glassEffect().padding()
    }
    .sheet(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } })) {
      if let exported { Share(image: exported) }
    }
    .onPencilDoubleTap { _ in
      guard UserDefaults.standard.object(forKey: "pencilMenu") as? Bool != false else { return }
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
  let pencilOnly: Bool
  func makeUIView(context: Context) -> PKCanvasView {
    canvas.isOpaque = false
    canvas.backgroundColor = .clear
    canvas.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
    canvas.isScrollEnabled = false
    return canvas
  }
  func updateUIView(_ view: PKCanvasView, context: Context) {
    view.tool = tool
    view.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
  }
}
private struct Share: UIViewControllerRepresentable {
  let image: UIImage
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [image], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
