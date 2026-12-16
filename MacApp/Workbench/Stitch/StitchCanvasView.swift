import ScanSewAppCore
import StitchKit
import SwiftUI

struct StitchCanvasView: View {
    let model: StitchEditorModel
    let renderer: StitchPreviewRenderer
    let plan: StitchPlan
    let cropEdge: VerticalEdge?
    let drawing: StitchRedaction.Kind?
    @Binding var detailed: Bool
    @Binding var keyboardSide: StitchEditorModel.SeamSide
    @FocusState private var focused: Bool

    var body: some View {
        StitchPreview(renderer: renderer, plan: plan, model: model, cropEdge: cropEdge,
                      drawing: drawing, detailed: $detailed)
            .focusable(interactions: .edit)
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: model.seamMode.focusedIndex) { _, index in
                if index != nil { focused = true }
            }
            .onChange(of: keyboardSide) { focused = model.seamMode.focusedIndex != nil }
            .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                guard let index = model.seamMode.focusedIndex, model.draggedSeam == nil else { return .ignored }
                let direction: CGFloat = key.key == .upArrow ? -1 : 1
                let step: CGFloat = key.modifiers.contains(.shift) ? 10 : 1
                model.dragSeam(index, side: keyboardSide, translation: direction * step, pointsPerPixel: 1)
                model.finishSeamDrag(index: index, side: keyboardSide)
                return .handled
            }
            .onKeyPress(.escape) {
                guard model.seamMode != .browsing else { return .ignored }
                model.closeSeamEditor()
                return .handled
            }
    }
}

struct StitchRectangleGesture: View {
    let scale: CGFloat
    let kind: StitchRedaction.Kind
    let submit: (StitchRedaction) -> Void
    @GestureState private var selection: CGRect?

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, _ in
                guard let selection else { return }
                let path = Path(selection)
                context.fill(path, with: .color(.accentColor.opacity(0.2)))
                context.stroke(path, with: .color(.accentColor), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .updating($selection) { value, selection, _ in selection = rect(for: value, size: proxy.size) }
                .onEnded { value in
                    let rect = rect(for: value, size: proxy.size)
                    guard rect.width > 0, rect.height > 0, scale > 0 else { return }
                    submit(StitchRedaction(kind: kind, rectangle: rect.applying(.init(scaleX: 1 / scale, y: 1 / scale))))
                })
        }
        .accessibilityHidden(true)
    }

    private func rect(for value: DragGesture.Value, size: CGSize) -> CGRect {
        let first = value.startLocation
        let last = value.location
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                      width: abs(first.x - last.x), height: abs(first.y - last.y))
            .intersection(CGRect(origin: .zero, size: size))
    }
}
