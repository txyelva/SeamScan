import ScanSewAppCore
import ScanKit
import SwiftUI

/// 裁边：在**完整原图**上自由拖动四角；双页还可以沿上下两条边拖动中缝的两端。
/// 只改记录的几何信息，原图不动，随时可以「重置为检测结果」或「整张原图」。
struct ScanCropEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let page: ScanReviewModel.DraftPage
    let model: ScanReviewModel
    @State private var source: UIImage?
    @State private var failed = false
    @State private var quad: DocumentQuad
    /// 中缝两端在上 / 下边上的位置（0 = 左角，1 = 右角）。外框角移动时中缝跟着走。
    @State private var gutterTop: Double?
    @State private var gutterBottom: Double?

    init(page: ScanReviewModel.DraftPage, model: ScanReviewModel) {
        self.page = page
        self.model = model
        let geometry = model.cropGeometry(for: page)
        _quad = State(initialValue: geometry.quad)
        let (top, bottom) = Self.parameters(of: geometry)
        _gutterTop = State(initialValue: top)
        _gutterBottom = State(initialValue: bottom)
    }

    private var isSpread: Bool { gutterTop != nil }

    private var geometry: ScanReviewModel.CropGeometry {
        guard let gutterTop, let gutterBottom else { return .init(quad: quad, gutter: nil) }
        return .init(quad: quad, gutter: GutterLine(top: Self.lerp(quad.topLeft, quad.topRight, gutterTop),
                                                    bottom: Self.lerp(quad.bottomLeft, quad.bottomRight, gutterBottom)))
    }

    private var isValid: Bool {
        guard quad.isValid else { return false }
        guard let gutter = geometry.gutter else { return true }
        return quad.split(at: gutter).count == 2
    }

    var body: some View {
        VStack(spacing: 12) {
            if let source {
                GeometryReader { proxy in
                    let frame = fittedFrame(for: source.size, in: proxy.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: source)
                            .resizable()
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                            .accessibilityLabel("完整原图")
                        outline(in: frame)
                        ForEach(Corner.allCases, id: \.self) { corner in cornerHandle(corner, frame: frame) }
                        if isSpread {
                            gutterHandle(top: true, frame: frame)
                            gutterHandle(top: false, frame: frame)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .coordinateSpace(.named("裁边原图"))
                }
                Text(isSpread ? "拖动四角对准书页外缘，拖动黄色圆点对准中缝。" : "拖动四角对准纸张边缘。原图不会被裁掉，随时可以再改。")
                    .font(.footnote)
                    .foregroundStyle(SilkTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassBar()
                    .padding(.horizontal)
            } else if failed {
                ContentUnavailableView("无法读取原图", systemImage: "exclamationmark.triangle",
                                       description: Text("请关闭后重试，或重新拍这一页。"))
            } else {
                ProgressView("正在读取原图…").frame(maxHeight: .infinity)
            }
        }
        .padding(.bottom)
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .navigationTitle(isSpread ? "调整两页和中缝" : "裁边")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    if model.applyCrop(geometry, toPageWithID: page.id) { dismiss() }
                }
                .buttonStyle(.glassProminent)
                .tint(SilkTheme.actionFill)
                .foregroundStyle(.white)
                .disabled(source == nil || !isValid)
                .accessibilityIdentifier("crop.done")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("重置为检测结果", systemImage: "arrow.counterclockwise") { reset(to: model.detectedCropGeometry(for: page)) }
                    .labelStyle(.titleAndIcon)
                Spacer()
                Button("整张原图", systemImage: "arrow.up.left.and.arrow.down.right") { useFullImage() }
                    .labelStyle(.titleAndIcon)
            }
        }
        .task(id: page.id) {
            do {
                let image = try await model.fullOriginal(for: page)
                try Task.checkCancellation()
                source = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    // MARK: 绘制与手势

    private func outline(in frame: CGRect) -> some View {
        let geometry = geometry
        return Canvas { context, size in
            var outer = Path()
            outer.addLines(quad.corners.map { point($0, in: frame) })
            outer.closeSubpath()
            // 框外压暗，框内保持原样
            var dim = Path(CGRect(origin: .zero, size: size))
            dim.addPath(outer)
            context.fill(dim, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
            context.stroke(outer, with: .color(SilkTheme.actionFill), lineWidth: 2.5)
            if let gutter = geometry.gutter {
                var line = Path()
                line.move(to: point(gutter.top, in: frame))
                line.addLine(to: point(gutter.bottom, in: frame))
                context.stroke(line, with: .color(.yellow), style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
            }
        }
        .allowsHitTesting(false)
    }

    private func cornerHandle(_ corner: Corner, frame: CGRect) -> some View {
        Circle()
            .fill(.white)
            .overlay { Circle().strokeBorder(SilkTheme.actionFill, lineWidth: 3) }
            .frame(width: 20, height: 20)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(corner.title)
            .accessibilityIdentifier("crop.\(corner)")
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("裁边原图")).onChanged { drag in
                var candidate = quad
                candidate[keyPath: corner.key] = normalized(drag.location, in: frame)
                if Self.accepts(candidate, gutterTop: gutterTop, gutterBottom: gutterBottom) { quad = candidate }
            })
            .position(point(quad[keyPath: corner.key], in: frame))
    }

    private func gutterHandle(top: Bool, frame: CGRect) -> some View {
        let a = top ? quad.topLeft : quad.bottomLeft
        let b = top ? quad.topRight : quad.bottomRight
        let t = (top ? gutterTop : gutterBottom) ?? 0.5
        return Circle()
            .fill(.yellow)
            .overlay { Circle().strokeBorder(.black.opacity(0.7), lineWidth: 2) }
            .frame(width: 20, height: 20)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(top ? "中缝上端" : "中缝下端")
            .accessibilityIdentifier(top ? "crop.gutterTop" : "crop.gutterBottom")
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("裁边原图")).onChanged { drag in
                // 中缝端点只能沿外框的上 / 下边移动
                let p = normalized(drag.location, in: frame)
                let value = min(0.95, max(0.05, Self.project(p, a, b, aspect: frame.width / max(1, frame.height))))
                if Self.accepts(quad, gutterTop: top ? value : gutterTop, gutterBottom: top ? gutterBottom : value) {
                    if top { gutterTop = value } else { gutterBottom = value }
                }
            })
            .position(point(Self.lerp(a, b, t), in: frame))
    }

    private func reset(to geometry: ScanReviewModel.CropGeometry) {
        quad = geometry.quad
        let (top, bottom) = Self.parameters(of: geometry)
        if isSpread {
            gutterTop = top ?? 0.5
            gutterBottom = bottom ?? 0.5
        }
    }

    /// 外框放到整张原图（双页的中缝保持在上下边上的相对位置）
    private func useFullImage() { quad = .full }

    private func fittedFrame(for size: CGSize, in container: CGSize) -> CGRect {
        let scale = min(max(1, container.width - 44) / max(1, size.width), max(1, container.height - 44) / max(1, size.height))
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: (container.width - width) / 2, y: (container.height - height) / 2, width: width, height: height)
    }

    private func point(_ p: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + p.x * frame.width, y: frame.maxY - p.y * frame.height)
    }

    private func normalized(_ location: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: min(1, max(0, (location.x - frame.minX) / frame.width)),
                y: min(1, max(0, 1 - (location.y - frame.minY) / frame.height)))
    }

    // MARK: 几何

    nonisolated static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    /// p 在线段 a→b 上的投影参数（按画面宽高比换算到同一尺度）
    nonisolated static func project(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, aspect: Double = 1) -> Double {
        let dx = (b.x - a.x) * aspect, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return 0.5 }
        return ((p.x - a.x) * aspect * dx + (p.y - a.y) * dy) / length
    }

    nonisolated static func parameters(of geometry: ScanReviewModel.CropGeometry) -> (Double?, Double?) {
        guard let gutter = geometry.gutter else { return (nil, nil) }
        let q = geometry.quad
        return (min(0.95, max(0.05, project(gutter.top, q.topLeft, q.topRight))),
                min(0.95, max(0.05, project(gutter.bottom, q.bottomLeft, q.bottomRight))))
    }

    nonisolated static func accepts(_ quad: DocumentQuad, gutterTop: Double?, gutterBottom: Double?) -> Bool {
        guard quad.isValid else { return false }
        guard let gutterTop, let gutterBottom else { return true }
        let gutter = GutterLine(top: lerp(quad.topLeft, quad.topRight, gutterTop),
                                bottom: lerp(quad.bottomLeft, quad.bottomRight, gutterBottom))
        return quad.split(at: gutter).count == 2
    }

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomRight, bottomLeft

        var key: WritableKeyPath<DocumentQuad, CGPoint> {
            switch self {
            case .topLeft: \.topLeft
            case .topRight: \.topRight
            case .bottomRight: \.bottomRight
            case .bottomLeft: \.bottomLeft
            }
        }

        var title: Text {
            switch self {
            case .topLeft: Text("左上角")
            case .topRight: Text("右上角")
            case .bottomRight: Text("右下角")
            case .bottomLeft: Text("左下角")
            }
        }
    }
}
