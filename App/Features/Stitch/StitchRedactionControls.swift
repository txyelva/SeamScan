import StitchKit
import SwiftUI

struct StitchRedactionControls: View {
    @Binding var kind: StitchRedaction.Kind
    @Binding var drawing: Bool
    let canUndo: Bool
    let undo: () -> Void
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("撤销", action: undo).disabled(!canUndo)
                Spacer()
                Text("打码").font(.headline)
                Spacer()
                Button("完成", action: finish).fontWeight(.semibold)
            }
            Picker("打码效果", selection: $kind) {
                Text("马赛克").tag(StitchRedaction.Kind.mosaic)
                Text("模糊").tag(StitchRedaction.Kind.blur)
            }
            .pickerStyle(.segmented)
            Button {
                drawing.toggle()
            } label: {
                Label(drawing ? "切换到滚动" : "继续涂抹", systemImage: drawing ? "hand.draw" : "paintbrush")
            }
        }
        .padding()
        .background(.regularMaterial)
    }
}

struct StitchRedactionGesture: View {
    let scale: CGFloat
    let kind: StitchRedaction.Kind
    let submit: (StitchRedaction) -> Void
    @State private var points: [CGPoint] = []

    var body: some View {
        Canvas { context, _ in
            guard let first = points.first else { return }
            var trace = Path()
            trace.move(to: first)
            for point in points.dropFirst() { trace.addLine(to: point) }
            context.stroke(
                trace, with: .color(.accentColor.opacity(0.45)),
                style: StrokeStyle(lineWidth: 28, lineCap: .round, lineJoin: .round)
            )
            context.fill(
                Path(ellipseIn: CGRect(x: first.x - 14, y: first.y - 14, width: 28, height: 28)),
                with: .color(.accentColor.opacity(0.3))
            )
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if points.isEmpty { points.append(value.startLocation) }
                    if let last = points.last, hypot(value.location.x - last.x, value.location.y - last.y) > 1 {
                        points.append(value.location)
                    }
                }
                .onEnded { value in
                    let trace = points + [value.location]
                    points = []
                    guard scale > 0 else { return }
                    submit(StitchRedaction(
                        kind: kind,
                        points: trace.map { CGPoint(x: $0.x / scale, y: $0.y / scale) },
                        radius: 14 / scale
                    ))
                }
        )
        .accessibilityHidden(true)
    }
}
