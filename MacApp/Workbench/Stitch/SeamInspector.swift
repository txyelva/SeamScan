import ScanSewAppCore
import StitchKit
import SwiftUI

struct SeamInspector: View {
    let model: StitchEditorModel
    @Binding var cropEdge: VerticalEdge?
    @Binding var drawing: StitchRedaction.Kind?
    @Binding var keyboardSide: StitchEditorModel.SeamSide
    @State private var redactionKind = StitchRedaction.Kind.mosaic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let plan = model.plan {
                    let size = model.screenshotFrame.layout(for: plan.canvasSize).size
                    Text("整图导出").font(.headline)
                    ScreenshotFramePicker(model: model)
                        .disabled(!model.canEdit || model.seamMode != .browsing)
                    Text("\(Int(size.width)) × \(Int(size.height)) px")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if model.hasSideRails {
                    Picker("侧栏", selection: Binding(get: { model.railMode }, set: model.setRailMode)) {
                        Text("保留一份").tag(SideRailMode.singleChrome)
                        Text("裁去侧栏").tag(SideRailMode.cropRail)
                        Text("原样保留").tag(SideRailMode.keepOriginal)
                    }
                    .disabled(!model.canEdit || model.seamMode != .browsing || drawing != nil)
                }
                if model.plan?.seams.isEmpty == false {
                    Divider()
                    Text("拼缝").font(.headline)
                    if !model.redactions.isEmpty {
                        Text("撤销打码后可调整拼缝。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.seamMode != .browsing {
                    Button("返回长图", action: model.closeSeamEditor)
                }
                if model.seamMode.focusedIndex != nil {
                    Picker("方向键调整", selection: $keyboardSide) {
                        Text("上方").tag(StitchEditorModel.SeamSide.upper)
                        Text("下方").tag(StitchEditorModel.SeamSide.lower)
                    }
                    .pickerStyle(.segmented)
                    Text("↑ ↓  1 px    ⇧ ↑ ↓  10 px").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.plan?.seams ?? [], id: \.index) { seam in
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            drawing = nil
                            model.finishSeamFocus()
                            model.openSeamEditor()
                            model.focusSeam(seam.index)
                        } label: {
                            HStack {
                                Text("拼缝 \(seam.index + 1)")
                                Spacer()
                                Text(seam.overlap.confidence, format: .percent.precision(.fractionLength(0)))
                                if seam.isLowConfidence { Text("待确认").foregroundStyle(.orange) }
                            }
                        }
                        .disabled(!model.canEditSeams)
                        .accessibilityIdentifier("mac.stitch.seam.\(seam.index)")
                        if model.seamMode.focusedIndex == seam.index {
                            HStack {
                                Button("撤销") { model.undoSeamAdjustment(seam.index) }
                                    .disabled(!model.canUndoSeamAdjustment(seam.index) || model.draggedSeam != nil)
                                Button("恢复自动") { model.resetSeam(seam.index) }
                                    .disabled(!model.isSeamAdjusted(seam.index) || model.draggedSeam != nil)
                            }
                        }
                    }
                }
                Divider()
                Group {
                    HStack {
                        Text("首尾裁剪").font(.headline)
                        Spacer()
                        Button("重置") {
                            cropEdge = .top
                            model.setCrop(StitchCrop(top: 0, bottom: 0))
                        }
                        .disabled(drawing != nil || (model.crop.top == 0 && model.crop.bottom == 0))
                    }
                    cropSlider("顶部", edge: .top)
                    cropSlider("底部", edge: .bottom)
                    Divider()
                    Text("打码").font(.headline)
                    Picker("打码效果", selection: $redactionKind) {
                        Text("马赛克").tag(StitchRedaction.Kind.mosaic)
                        Text("模糊").tag(StitchRedaction.Kind.blur)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: redactionKind) { _, kind in if drawing != nil { drawing = kind } }
                    HStack {
                        Button(drawing == nil ? "框选区域" : "结束框选") {
                            drawing = drawing == nil ? redactionKind : nil
                        }
                        Button("撤销打码", action: model.undoRedaction).disabled(model.redactions.isEmpty)
                    }
                    if model.statusBarAvailable {
                        Button(model.isStatusBarCleaned ? "还原状态栏" : "清理状态栏", action: model.toggleStatusBar)
                    }
                }
                .disabled(!model.canEdit || model.seamMode != .browsing)
            }
            .padding(14)
        }
        .frame(width: 244)
        .background(.background)
    }

    private func cropSlider(_ title: String, edge: VerticalEdge) -> some View {
        let value = edge == .top ? model.crop.top : model.crop.bottom
        let other = edge == .top ? model.crop.bottom : model.crop.top
        let maximum = max(1, model.uncroppedHeight - other - 1)
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(title)  \(value) px").font(.caption)
            Slider(value: Binding(get: { Double(value) }, set: { offset in
                cropEdge = edge
                let crop = edge == .top ? StitchCrop(top: Int(offset), bottom: other)
                    : StitchCrop(top: other, bottom: Int(offset))
                model.setCrop(crop)
            }), in: 0...Double(maximum), step: 1) { Text(title) }
                .labelsHidden()
        }
        .disabled(drawing != nil || model.uncroppedHeight - other <= 1)
    }
}
