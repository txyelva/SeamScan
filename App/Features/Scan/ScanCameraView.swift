import AVFoundation
import ScanKit
import SwiftUI

/// 自研扫描相机（暗房风格）：单页 / 书籍双页切换、实时页面框与中缝线、闪光灯、自动 / 手动快门、连拍队列。
/// 每次拍照都保留完整原图和当时的检测结果，裁切在审片页才按检测结果显示，随时可在原图上调整。
struct ScanCameraView: View {
    @State private var model: ScanCameraModel
    let onFinish: ([ScanCapture]) -> Void
    let onCancel: () -> Void
    @State private var flashOpacity = 0.0
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let darkroom = SilkTheme.darkroom
    static let outline = SilkTheme.guide
    static let gutterColor = SilkTheme.binding

    init(model: ScanCameraModel, onFinish: @escaping ([ScanCapture]) -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.onFinish = onFinish
        self.onCancel = onCancel
    }

    var body: some View {
        ZStack {
            Self.darkroom.ignoresSafeArea()
            VStack(spacing: 12) {
                topBar
                viewfinder
                    .frame(maxHeight: .infinity)
                bottomBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            if model.phase == .denied || model.phase == .unavailable { permissionPanel }
            Color.white.opacity(flashOpacity).ignoresSafeArea().allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task { await model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.shutterCount) {
            guard !reduceMotion else { return }
            flashOpacity = 0.55
            withAnimation(.easeOut(duration: 0.25)) { flashOpacity = 0 }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.captures.count)
        .statusBarHidden()
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                Label("关闭", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(SilkTheme.symbol)
                    .frame(width: SilkTheme.hitSize, height: SilkTheme.hitSize)
                    .background(.white.opacity(0.10), in: .circle)
                    .contentShape(.circle)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("camera.close")

            Spacer(minLength: 0)
            modePicker
            Spacer(minLength: 0)

            Button {
                model.flash = model.flash.next
            } label: {
                Image(systemName: model.flash.systemImage)
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(model.flash == .on ? 0.24 : 0.10), in: .circle)
            }
            .accessibilityLabel("闪光灯")
            .accessibilityValue(model.flash.title)
            .accessibilityIdentifier("camera.flash")
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(ScanCaptureMode.allCases) { mode in
                let selected = model.mode == mode
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { model.setMode(mode) }
                } label: {
                    Text(mode.displayName)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .foregroundStyle(selected ? Self.darkroom : .white.opacity(0.82))
                        .background(selected ? Self.outline : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("camera.mode.\(mode.rawValue)")
            }
        }
        .padding(3)
        .background(.white.opacity(0.10), in: .capsule)
    }

    // MARK: 取景

    private var viewfinder: some View {
        GeometryReader { geometry in
            let frame = Self.fit(CGSize(width: 3, height: 4), in: geometry.size)
            ZStack(alignment: .topLeading) {
                previewContent
                    .frame(width: frame.width, height: frame.height)
                    .clipShape(.rect(cornerRadius: 18))
                    .position(x: frame.midX, y: frame.midY)
                overlay(in: frame)
                hintPill
                    .position(x: frame.midX, y: frame.maxY - 30)
            }
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        switch model.source.preview {
        case .session(let object):
            if let session = object as? AVCaptureSession {
                CameraPreviewView(session: session).background(.black)
            } else {
                Color.black
            }
        case .still(let image):
            Image(uiImage: image).resizable().scaledToFit().background(.black)
        case .none:
            Color.black
        }
    }

    private func overlay(in frame: CGRect) -> some View {
        let detection = model.detection
        let mode = model.mode
        return Canvas { context, _ in
            func point(_ p: CGPoint) -> CGPoint {
                CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + (1 - p.y) * frame.height)
            }
            if let detection {
                let corners = detection.quad.corners.map(point)
                var path = Path()
                path.addLines(corners)
                path.closeSubpath()
                let solid = detection.status == .found
                context.fill(path, with: .color(SilkTheme.actionFill.opacity(solid ? 0.08 : 0.04)))
                context.stroke(path, with: .color(Self.outline.opacity(solid ? 1 : 0.6)),
                               style: StrokeStyle(lineWidth: 2, lineJoin: .round, dash: solid ? [] : [8, 6]))
                for corner in corners {
                    let point = Path(ellipseIn: CGRect(x: corner.x - 4, y: corner.y - 4, width: 8, height: 8))
                    context.fill(point, with: .color(.white))
                    context.stroke(point, with: .color(SilkTheme.actionFill), lineWidth: 1.5)
                }
                if let gutter = Self.visibleGutter(in: detection, mode: mode) {
                    var line = Path()
                    line.move(to: point(gutter.top))
                    line.addLine(to: point(gutter.bottom))
                    context.stroke(line, with: .color(Self.gutterColor),
                                   style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10, 7]))
                    let label = context.resolve(Text("中缝").font(.caption.weight(.bold)).foregroundStyle(.black))
                    let top = point(gutter.top)
                    let size = label.measure(in: CGSize(width: 80, height: 30))
                    let badge = CGRect(x: top.x - size.width / 2 - 8, y: top.y + 8, width: size.width + 16, height: size.height + 6)
                    context.fill(Path(roundedRect: badge, cornerRadius: badge.height / 2), with: .color(Self.gutterColor))
                    context.draw(label, at: CGPoint(x: badge.midX, y: badge.midY))
                }
            }
            if mode == .bookSpread, detection?.gutter == nil {
                // 还没认准中缝：中间给一条淡淡的引导线
                var guide = Path()
                guide.move(to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.12))
                guide.addLine(to: CGPoint(x: frame.midX, y: frame.maxY - frame.height * 0.12))
                context.stroke(guide, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 2, dash: [4, 8]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(detection == nil ? "没有找到页面" : mode == .bookSpread ? "已框出两页" : "已框出页面")
        .accessibilityIdentifier("camera.overlay")
    }

    static func visibleGutter(in detection: PageDetection, mode: ScanCaptureMode) -> GutterLine? {
        guard mode == .bookSpread, detection.mode == .bookSpread else { return nil }
        return detection.gutter
    }

    private var hintPill: some View {
        let found = model.detection?.status == .found
        return Label(model.hint, systemImage: found ? "viewfinder" : "exclamationmark.viewfinder")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Self.darkroom.opacity(0.86), in: .capsule)
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
            .accessibilityIdentifier("camera.hint")
    }

    // MARK: 底栏

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if let message = model.errorMessage {
                Text(message).font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            HStack(alignment: .center) {
                thumbnails
                    .frame(width: 92, alignment: .leading)
                Spacer(minLength: 0)
                shutter
                Spacer(minLength: 0)
                Button {
                    model.stop()
                    onFinish(model.captures)
                } label: {
                    Text(model.captures.isEmpty ? "完成" : "去审片")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 16)
                        .frame(minWidth: 92, minHeight: 44)
                        .background(SilkTheme.actionFill, in: .capsule)
                        .opacity(model.captures.isEmpty ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(model.captures.isEmpty)
                .accessibilityIdentifier("camera.done")
            }
            Button {
                model.setAutoCapture(!model.autoCapture)
            } label: {
                Label(model.autoCapture ? "自动拍摄：开" : "自动拍摄：关",
                      systemImage: model.autoCapture ? "a.circle.fill" : "hand.tap")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: SilkTheme.hitSize)
                    .background(.white.opacity(model.autoCapture ? 0.16 : 0.08), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("camera.auto")
        }
    }

    private var shutter: some View {
        Button {
            Task { await model.capture() }
        } label: {
            ZStack {
                Circle().stroke(.white.opacity(0.35), lineWidth: 4).frame(width: 84, height: 84)
                if model.autoCapture {
                    Circle()
                        .trim(from: 0, to: model.stability)
                        .stroke(Self.outline, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 84, height: 84)
                        .animation(reduceMotion ? nil : .linear(duration: 0.1), value: model.stability)
                }
                Circle().fill(.white).frame(width: 68, height: 68)
                    .scaleEffect(model.isCapturing ? 0.9 : 1)
            }
            .frame(width: 88, height: 88)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(model.phase != .running || model.isCapturing)
        .accessibilityLabel("拍照")
        .accessibilityIdentifier("camera.shutter")
    }

    private var thumbnails: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                ForEach(Array(model.captures.suffix(3).enumerated()), id: \.element.id) { index, capture in
                    Group {
                        if let thumbnail = capture.thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                        } else {
                            Color.white.opacity(0.2)
                        }
                    }
                    .frame(width: 48, height: 64)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.6), lineWidth: 1))
                    .rotationEffect(.degrees(Double(index - min(2, model.captures.count - 1)) * 6))
                }
            }
            .frame(width: 64, height: 72)
            if !model.captures.isEmpty {
                Text(model.captures.count, format: .number)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 7)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(SilkTheme.actionFill, in: .capsule)
                    .offset(x: 8, y: -6)
            }
        }
        .contextMenu {
            if !model.captures.isEmpty {
                Button("删除上一张", systemImage: "trash", role: .destructive) { model.removeLastCapture() }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("已拍 \(model.captures.count) 页")
        .accessibilityIdentifier("camera.count")
    }

    private var permissionPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text(model.phase == .denied ? "需要相机权限" : "相机不可用").font(.title3.bold())
            Text(model.phase == .denied ? "在系统设置里允许「天衣无缝」使用相机；也可以关闭相机，从相册导入文档照片。"
                 : "这台设备暂时打不开相机。可以关闭相机，从相册导入文档照片。")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.75))
            if model.phase == .denied {
                Button("打开系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(SilkAction(height: 48))
            }
            Button("返回，从相册导入") { onCancel() }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .padding(24)
        .background(Self.darkroom.opacity(0.96), in: .rect(cornerRadius: 24))
        .padding(28)
    }

    static func fit(_ aspect: CGSize, in size: CGSize) -> CGRect {
        let scale = min(size.width / aspect.width, size.height / aspect.height)
        let w = aspect.width * scale, h = aspect.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}
