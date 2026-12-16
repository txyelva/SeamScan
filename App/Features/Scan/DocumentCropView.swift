import ImageIO
import ScanKit
import SwiftUI

struct ImportedScan: Identifiable, Sendable {
    let id = UUID()
    let image: CGImage
    let preview: CGImage
    let detectedQuad: DocumentQuad?

    @concurrent
    nonisolated static func prepare(from data: Data) async throws -> ImportedScan {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ScanError.processingFailed
        }
        func load(maximumSide: Int) throws -> CGImage {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumSide,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw ScanError.processingFailed
            }
            return image
        }
        // 限制超高分辨率照片解码和矫正的内存开销，保留常规 12 MP 照片的分辨率。
        let preview = try load(maximumSide: 1200)
        let quad = try? await VisionDocumentDetector().detectQuad(in: preview)
        try Task.checkCancellation()
        return try ImportedScan(image: load(maximumSide: 4096), preview: preview, detectedQuad: quad)
    }
}

struct DocumentCropView: View {
    let draft: ImportedScan
    let onFinish: (CGImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var quad: DocumentQuad
    @State private var correcting = false
    @State private var correctionFailed = false

    init(draft: ImportedScan, onFinish: @escaping (CGImage) -> Void) {
        self.draft = draft
        self.onFinish = onFinish
        _quad = State(initialValue: draft.detectedQuad ?? .full)
    }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let frame = fittedFrame(in: geometry.size)

                ZStack(alignment: .topLeading) {
                    Image(decorative: draft.preview, scale: 1)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)

                    Path { outline in
                        outline.addLines(Corner.allCases.map { point(for: quad[keyPath: $0.key], in: frame) })
                        outline.closeSubpath()
                    }
                    .stroke(.tint, lineWidth: 2)
                    .allowsHitTesting(false)

                    ForEach(Corner.allCases, id: \.self) { corner in
                        handle(corner, frame: frame)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .coordinateSpace(.named("扫描照片"))
            }

            Group {
                if correcting {
                    ProgressView("正在矫正…")
                } else {
                    Text(draft.detectedQuad == nil ? "未找到纸张边缘，请拖动圆点标出四角。" : "拖动圆点，让四个角对准纸张边缘。")
                        .font(.footnote)
                        .foregroundStyle(SilkTheme.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassBar()
            .padding(.horizontal)
        }
        .padding(.bottom)
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .navigationTitle("调整纸张边缘")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(correcting)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(correcting)
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("继续") { correct() }
                    .buttonStyle(.glassProminent)
                    .tint(SilkTheme.actionFill)
                    .foregroundStyle(.white)
                    .disabled(correcting)
            }
            ToolbarItem(placement: .bottomBar) {
                Button("重置四角", systemImage: "arrow.counterclockwise") {
                    quad = draft.detectedQuad ?? .full
                }
                .disabled(correcting)
            }
        }
        .alert("无法矫正这张照片", isPresented: $correctionFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请调整四角后重试。")
        }
    }

    private func handle(_ corner: Corner, frame: CGRect) -> some View {
        Circle()
            .fill(.white)
            .overlay { Circle().strokeBorder(.black.opacity(0.8), lineWidth: 2) }
            .frame(width: 18, height: 18)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(corner.title)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("扫描照片")).onChanged { drag in
                guard !correcting else { return }
                var candidate = quad
                candidate[keyPath: corner.key] = CGPoint(
                    x: min(1, max(0, (drag.location.x - frame.minX) / frame.width)),
                    y: min(1, max(0, 1 - (drag.location.y - frame.minY) / frame.height))
                )
                if candidate.isValid { quad = candidate }
            })
            .position(point(for: quad[keyPath: corner.key], in: frame))
    }

    private func fittedFrame(in size: CGSize) -> CGRect {
        let scale = min(max(1, size.width - 44) / CGFloat(draft.preview.width),
                        max(1, size.height - 44) / CGFloat(draft.preview.height))
        let width = CGFloat(draft.preview.width) * scale
        let height = CGFloat(draft.preview.height) * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func point(for corner: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + corner.x * frame.width, y: frame.maxY - corner.y * frame.height)
    }

    private func correct() {
        guard !correcting else { return }
        correcting = true
        Task {
            defer { correcting = false }
            do {
                onFinish(try await Self.correct(draft.image, quad: quad))
            } catch {
                correctionFailed = true
            }
        }
    }

    @concurrent
    private nonisolated static func correct(_ image: CGImage, quad: DocumentQuad) async throws -> CGImage {
        try VisionDocumentDetector().perspectiveCorrect(image, quad: quad)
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
