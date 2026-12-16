import ScanSewAppCore
import StitchKit
import SwiftUI

struct ScreenshotFramePicker: View {
    let model: StitchEditorModel

    var body: some View {
        Picker("截图外框", selection: Binding(get: { model.screenshotFrame }, set: model.setScreenshotFrame)) {
            ForEach(ScreenshotFrame.allCases, id: \.self) { frame in
                Text(frame.title).tag(frame)
            }
        }
        .accessibilityIdentifier("stitch.frame")
    }
}

struct StitchPreview: View {
    let renderer: StitchPreviewRenderer
    let plan: StitchPlan
    let model: StitchEditorModel
    let cropEdge: VerticalEdge?
    let drawing: StitchRedaction.Kind?

    @Environment(\.displayScale) private var displayScale
    @Binding var detailed: Bool
    @State private var scrollPosition = ScrollPosition()
    @State private var viewport = CGRect.zero

    var body: some View {
        GeometryReader { proxy in
            let frame = (model.seamMode == .browsing ? model.screenshotFrame : .plain).layout(for: plan.canvasSize)
            let scale = proxy.size.width * (detailed ? 2 : 1) / frame.size.width
            let width = plan.canvasSize.width * scale
            let imageWidth = Int(plan.canvasSize.width)
            let targetPixelWidth = StitchPreviewTile.targetPixelWidth(
                viewWidth: width, displayScale: displayScale, imageWidth: imageWidth
            )
            let tiledPlan = model.tiledPreviewPlan ?? plan
            let height = tiledPlan.canvasSize.height * scale
            let tileCount = (Int(tiledPlan.canvasSize.height) + StitchPreviewTile.tileHeight - 1) / StitchPreviewTile.tileHeight
            let focusedSeam = plan.seams.first { $0.index == model.seamMode.focusedIndex }
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(spacing: 0) {
                    ForEach(0..<tileCount, id: \.self) { index in
                        let tile = StitchPreviewTile.make(
                            from: tiledPlan, top: index * StitchPreviewTile.tileHeight,
                            pixelWidth: detailed ? imageWidth : targetPixelWidth
                        )
                        StitchPreviewTileView(
                            tile: tile, renderer: renderer, fullPlan: tiledPlan,
                            redactions: model.visibleRedactions, statusBar: model.visibleStatusBar
                        )
                        .id([tile.id, model.editRevision, model.crop.top])
                        .frame(width: width, height: tile.plan.canvasSize.height * scale)
                        .background {
                            if frame.style != .plain {
                                FrameTile(layout: frame, tile: tile, scale: scale)
                            }
                        }
                    }
                }
                .frame(width: width)
                .overlay(alignment: .topLeading) {
                    if let drawing {
                        #if os(macOS)
                        StitchRectangleGesture(scale: scale, kind: drawing, submit: model.addRedaction)
                        #else
                        StitchRedactionGesture(scale: scale, kind: drawing, submit: model.addRedaction)
                        #endif
                    } else {
                        let visibleWidth = viewport.width > 0 ? min(width, viewport.width) : proxy.size.width
                        let centerX = min(width - visibleWidth / 2, max(visibleWidth / 2, viewport.midX))
                        if model.seamMode == .overview {
                            ZStack(alignment: .topLeading) {
                                ForEach(plan.seams, id: \.index) { seam in
                                    SeamLine(seam: seam, focused: false) { model.focusSeam(seam.index) }
                                        .frame(width: visibleWidth)
                                        .position(x: centerX, y: CGFloat(seam.canvasY) * scale)
                                }
                            }
                            .frame(width: width, height: height, alignment: .topLeading)
                        }
                    }
                }
                .padding(.horizontal, frame.side * scale)
                .padding(.top, frame.top * scale)
                .padding(.bottom, frame.bottom * scale)
            }
            .accessibilityHidden(focusedSeam != nil)
            .overlay {
                if let focusedSeam, let sourcePlan = model.focusedSeamSource,
                   let cut = model.focusedSeamCut(focusedSeam.index) {
                    SeamLivePreview(
                        model: model, renderer: renderer, sourcePlan: sourcePlan, seam: focusedSeam, cut: cut,
                        size: proxy.size, canvasSize: plan.canvasSize, width: width, scale: scale,
                        pixelWidth: targetPixelWidth, horizontalOffset: max(0, viewport.minX)
                    )
                    .id(focusedSeam.index)
                }
            }
            .scrollDisabled(drawing != nil || focusedSeam != nil)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                viewport = rect
            }
            .onChange(of: focusedSeam?.index) { oldIndex, index in
                guard index == nil, let oldIndex, let seam = plan.seams.first(where: { $0.index == oldIndex }) else { return }
                let y = max(0, CGFloat(seam.canvasY) * scale - proxy.size.height / 2)
                scrollPosition.scrollTo(point: CGPoint(x: max(0, viewport.minX), y: y))
            }
            .onChange(of: cropEdge) { _, edge in
                if let edge { scrollToCropEdge(edge) }
            }
            .onChange(of: plan.canvasSize.height) { _, _ in
                if let cropEdge { scrollToCropEdge(cropEdge) }
            }
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                guard model.seamMode.focusedIndex == nil else { return }
                if value.magnification > 1.15 { detailed = true }
                if value.magnification < 0.85 { detailed = false }
            })
            .onChange(of: detailed) { _, detailed in
                let ratio: CGFloat = detailed ? 2 : 0.5
                let centerX = viewport.midX * ratio - proxy.size.width / 2
                let centerY = viewport.midY * ratio - proxy.size.height / 2
                scrollPosition.scrollTo(point: CGPoint(x: max(0, centerX), y: max(0, centerY)))
            }
        }
        .onDisappear { model.closeSeamEditor() }
    }

    private func scrollToCropEdge(_ edge: VerticalEdge) {
        if edge == .top {
            scrollPosition.scrollTo(edge: .top)
        } else {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }
}

// Draw only the part of the frame belonging to a visible tile, including the two end caps.
private struct FrameTile: View {
    let layout: ScreenshotFrame.Layout
    let tile: StitchPreviewTile
    let scale: CGFloat

    var body: some View {
        let y = CGFloat(tile.id) + layout.top
        let rows = tile.plan.canvasSize.height
        let above = tile.id == 0 ? layout.top : 0
        let below = y + rows == layout.size.height - layout.bottom ? layout.bottom : 0
        Canvas { graphics, _ in
            graphics.withCGContext { context in
                context.translateBy(x: 0, y: (layout.size.height - y + above) * scale)
                context.scaleBy(x: scale, y: -scale)
                layout.draw(in: context)
            }
        }
        .frame(width: layout.size.width * scale, height: (rows + above + below) * scale)
        .offset(y: (below - above) * scale / 2)
        .allowsHitTesting(false)
    }
}

private struct StitchPreviewTileView: View {
    let tile: StitchPreviewTile
    let renderer: StitchPreviewRenderer
    let fullPlan: StitchPlan
    let redactions: [StitchRedaction]
    let statusBar: StitchStatusBar?

    @State private var visible = false
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                } else if failed {
                    Label("无法预览此处", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .task(id: visible ? tile : nil) {
                guard visible else {
                    image = nil
                    failed = false
                    return
                }
                do {
                    let result = try await renderer.render(tile, redactions: redactions, statusBar: statusBar, plan: fullPlan)
                    try Task.checkCancellation()
                    image = result
                    failed = false
                } catch is CancellationError {
                    // 快速滚动时，已离屏的图块不更新。
                } catch {
                    guard !Task.isCancelled else { return }
                    image = nil
                    failed = true
                }
            }
    }
}

/// 将包含相邻拼接内容的上下两条图带贴到固定拼缝。手势期间只调整裁切和位置。
private struct SeamLivePreview: View {
    let model: StitchEditorModel
    let renderer: StitchPreviewRenderer
    let sourcePlan: StitchPlan
    let seam: SeamMarker
    let cut: SeamCut
    let size: CGSize
    let canvasSize: CGSize
    let width: CGFloat
    let scale: CGFloat
    let pixelWidth: Int
    let horizontalOffset: CGFloat

    private struct Request: Equatable {
        let bands: SeamPreviewBands
        let width: Int
        let statusBar: StitchStatusBar?
    }

    @State private var rendered: (Request, SeamPreviewImages)?
    @State private var failed = false

    var body: some View {
        let sourceY = sourcePlan.seams[seam.index].canvasY
        let geometry = SeamFocusGeometry(viewportHeight: size.height, scale: scale, seamY: seam.canvasY,
                                         sourceSeamY: sourceY, cropTop: model.crop.top, lowerStart: cut.lowerStart)
        let lineY = geometry.lineY
        let bands = SeamPreviewBands(sourcePlan: sourcePlan, index: seam.index, viewportRows: Int(ceil(lineY / scale)))
        let request = Request(bands: bands, width: pixelWidth, statusBar: model.focusedSourceStatusBar)
        let images = rendered.flatMap { $0.0 == request ? $0.1 : nil }
        let upperHeight = min(lineY, CGFloat(seam.canvasY) * scale)
        let lowerHeight = min(lineY, (canvasSize.height - CGFloat(seam.canvasY)) * scale)

        ZStack(alignment: .topLeading) {
            SilkTheme.paper
            if let images {
                band(images.upper, rows: bands.upper, height: upperHeight, y: lineY - upperHeight,
                     imageY: upperHeight - CGFloat(bands.upper.count) * scale + geometry.upperShift)
                band(images.lower, rows: bands.lower, height: lowerHeight, y: lineY,
                     imageY: geometry.lowerShift)
                FocusedSeamDrag(model: model, index: seam.index, side: .upper,
                                scale: scale, hintX: size.width / 2, height: lineY)
                FocusedSeamDrag(model: model, index: seam.index, side: .lower,
                                scale: scale, hintX: size.width / 2, height: size.height - lineY)
                    .offset(y: lineY)
            } else {
                if failed {
                    Text("无法预览这处拼缝").font(.caption)
                        .position(x: size.width / 2, y: lineY + 36)
                } else {
                    ProgressView().position(x: size.width / 2, y: lineY + 36)
                }
            }
            SeamLine(seam: seam, focused: true, action: model.finishSeamFocus)
                .frame(width: size.width)
                .position(x: size.width / 2, y: lineY)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: request) {
            failed = false
            do {
                let images = try await renderer.seamBands(bands, plan: sourcePlan, pixelWidth: pixelWidth,
                                                          statusBar: request.statusBar)
                try Task.checkCancellation()
                rendered = (request, images)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func band(_ image: CGImage, rows: Range<Int>, height: CGFloat, y: CGFloat, imageY: CGFloat) -> some View {
        Color.clear.overlay(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: width, height: CGFloat(rows.count) * scale)
                .offset(x: -horizontalOffset, y: imageY)
        }
        .frame(width: size.width, height: height)
        .clipped()
        .offset(y: y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SeamFocusGeometry {
    let viewportHeight: CGFloat
    let scale: CGFloat
    let seamY: Int
    let sourceSeamY: Int
    let cropTop: Int
    let lowerStart: Int

    var lineY: CGFloat { viewportHeight / 2 }
    var upperShift: CGFloat { CGFloat(sourceSeamY - cropTop - seamY) * scale }
    var lowerShift: CGFloat { -CGFloat(lowerStart) * scale }
}

private struct SeamLine: View {
    let seam: SeamMarker
    let focused: Bool
    let action: () -> Void
    @Environment(\.displayScale) private var displayScale

    private var focusedWidth: CGFloat {
        #if os(macOS)
        1 / displayScale
        #else
        3
        #endif
    }

    var body: some View {
        ZStack {
            SeamRule()
                .stroke(SilkTheme.seam, style: StrokeStyle(lineWidth: focused ? focusedWidth : 2, dash: focused ? [] : [5, 4]))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Button(action: action) {
                Image(systemName: focused ? "checkmark" : "arrow.up.and.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(focused ? Color.white : SilkTheme.warningInk)
                    .frame(width: 38, height: 32)
                    .background(focused ? SilkTheme.actionFill : SilkTheme.card, in: .capsule)
                    .overlay {
                        Capsule().strokeBorder(SilkTheme.seam, lineWidth: focused ? 0 : 1.5)
                    }
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                    .frame(minWidth: 44, minHeight: 44)
                    .frame(maxWidth: focused ? nil : .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(focused ? "完成第 \(seam.index + 1) 处拼缝调整" : "调整第 \(seam.index + 1) 处拼缝")
            .accessibilityHint(focused ? "返回拼缝总览" : (seam.isLowConfidence ? "这处接缝需要确认" : "上下拖动图片微调"))
            .accessibilityIdentifier(focused ? "stitch.seam.finish" : "stitch.seam.\(seam.index)")
        }
        .frame(height: 44)
    }
}

nonisolated private struct SeamRule: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

private struct FocusedSeamDrag: View {
    let model: StitchEditorModel
    let index: Int
    let side: StitchEditorModel.SeamSide
    let scale: CGFloat
    let hintX: CGFloat
    let height: CGFloat
    @GestureState private var tracking = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
            .overlay(alignment: side == .upper ? .bottomLeading : .topLeading) {
                if height > 80 {
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SilkTheme.warningInk)
                        .frame(width: 34, height: 30)
                        .background(SilkTheme.card, in: .capsule)
                        .overlay(Capsule().strokeBorder(SilkTheme.seam.opacity(0.65)))
                        .shadow(color: .black.opacity(0.12), radius: 3)
                        .offset(x: hintX - 17, y: side == .upper ? -34 : 34)
                        .opacity(model.draggedSeam == nil ? 1 : 0.35)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($tracking) { _, tracking, _ in tracking = true }
                    .onChanged { value in
                        model.dragSeam(index, side: side, translation: value.translation.height, pointsPerPixel: scale)
                    }
                    .onEnded { value in
                        model.dragSeam(index, side: side, translation: value.translation.height, pointsPerPixel: scale)
                        model.finishSeamDrag(index: index, side: side)
                    }
            )
            .task(id: tracking) {
                guard !tracking else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                model.cancelSeamDrag(index: index, side: side)
            }
            .onDisappear { model.cancelSeamDrag(index: index, side: side) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(side == .upper ? "调整上图保留的末行" : "调整下图开始的位置")
            .accessibilityHint("上下拖动调整拼缝")
            .accessibilityIdentifier(side == .upper ? "stitch.seam.drag.upper" : "stitch.seam.drag.lower")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.dragSeam(index, side: side, translation: 12 * scale, pointsPerPixel: scale)
                case .decrement: model.dragSeam(index, side: side, translation: -12 * scale, pointsPerPixel: scale)
                @unknown default: return
                }
                model.finishSeamDrag(index: index, side: side)
            }
    }
}
