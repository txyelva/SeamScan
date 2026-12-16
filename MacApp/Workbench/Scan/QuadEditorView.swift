import ScanKit
import SwiftUI

struct QuadEditorView: View {
    private enum Corner: Int, CaseIterable {
        case topLeft, topRight, bottomRight, bottomLeft

        var name: String { ["左上角", "右上角", "右下角", "左下角"][rawValue] }
    }

    let image: CGImage
    let quad: DocumentQuad
    let apply: (DocumentQuad) -> Void
    @Namespace private var canvas
    @FocusState private var selected: Corner?
    @State private var dragQuad: DocumentQuad?

    var body: some View {
        GeometryReader { geometry in
            let factor = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
            ZStack {
                Image(decorative: image, scale: 1).resizable()
                Path { path in
                    path.addLines(points.map { position($0, in: size) })
                    path.closeSubpath()
                }
                .stroke(.orange, lineWidth: 2)
                ForEach(Corner.allCases, id: \.self) { corner in
                    Button {
                        selected = corner
                    } label: {
                        Circle()
                            .fill(.orange)
                            .strokeBorder(.white, lineWidth: selected == corner ? 3 : 1)
                            .frame(width: 17, height: 17)
                            .padding(5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(interactions: .edit)
                    .focused($selected, equals: corner)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                        nudge(corner, with: press.key)
                    }
                    .accessibilityLabel(corner.name)
                    .position(position(points[corner.rawValue], in: size))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(canvas))
                            .onChanged { value in
                                selected = corner
                                dragQuad = replacing(corner, with: CGPoint(x: value.location.x / max(1, size.width),
                                                                         y: 1 - value.location.y / max(1, size.height)))
                            }
                            .onEnded { _ in
                                if let dragQuad, dragQuad.isValid { apply(dragQuad) }
                                dragQuad = nil
                            })
                }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: canvas)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func nudge(_ corner: Corner, with key: KeyEquivalent) -> KeyPress.Result {
        var point = points[corner.rawValue]
        switch key {
        case .leftArrow: point.x -= 0.002
        case .rightArrow: point.x += 0.002
        case .upArrow: point.y += 0.002
        case .downArrow: point.y -= 0.002
        default: return .ignored
        }
        let candidate = replacing(corner, with: point)
        if candidate.isValid { apply(candidate) }
        return .handled
    }

    private var points: [CGPoint] {
        let current = dragQuad ?? quad
        return [current.topLeft, current.topRight, current.bottomRight, current.bottomLeft]
    }

    private func position(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }

    private func replacing(_ corner: Corner, with point: CGPoint) -> DocumentQuad {
        var updated = points
        updated[corner.rawValue] = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        return DocumentQuad(topLeft: updated[0], topRight: updated[1], bottomRight: updated[2], bottomLeft: updated[3])
    }
}
