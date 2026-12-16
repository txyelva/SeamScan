import AppKit
import ScanSewAppCore
import StitchKit
import SwiftUI
import UniformTypeIdentifiers

struct StitchWorkbenchView: View {
    @Binding var model: StitchEditorModel?
    let importURLs: ([URL]) -> Void
    let onSaved: (UUID) -> Void
    @State private var showInspector = true
    @State private var detailed = false
    @State private var cropEdge: VerticalEdge?
    @State private var drawing: StitchRedaction.Kind?
    @State private var keyboardSide = StitchEditorModel.SeamSide.lower

    var body: some View {
        VStack(spacing: 0) {
            if let model {
                HStack {
                    Button("选择图片或文件夹", systemImage: "folder") { pick(video: false) }
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                    Button("选择录屏视频", systemImage: "film") { pick(video: true) }
                    Spacer()
                    if model.plan != nil {
                        Button("检查器", systemImage: "sidebar.right") { showInspector.toggle() }
                            .labelStyle(.iconOnly)
                            .disabled(model.seamMode != .browsing || drawing != nil)
                            .help(showInspector ? "隐藏编辑工具" : "显示编辑工具")
                            .keyboardShortcut("i", modifiers: [.command, .option])
                        Toggle("放大预览", systemImage: "magnifyingglass.plus", isOn: $detailed)
                            .toggleStyle(.button)
                            .disabled(model.seamMode.focusedIndex != nil)
                    }
                }
                .disabled(model.phase == .exporting)
                .padding(10)
                Divider()
                editor(model)
                    .id(model.id)
                    .alert(model.notice ?? "", isPresented: Binding(
                        get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
                    )) { Button("好", role: .cancel) { model.notice = nil } }
            } else {
                ContentUnavailableView {
                    VStack(spacing: SilkTheme.gap) {
                        PaperStudy(subject: .stitch, width: 156)
                        Text("截图与长图").font(SilkTheme.heading).foregroundStyle(SilkTheme.ink)
                    }
                } description: {
                    Text("拖入单张截图加框或打码，也可以用多张图片、文件夹或录屏拼长图。")
                } actions: {
                    Button("选择图片或文件夹", systemImage: "folder") { pick(video: false) }
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("选择录屏视频", systemImage: "film") { pick(video: true) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SilkTheme.paper)
        .onChange(of: model?.id) {
            showInspector = true
            detailed = false
            cropEdge = nil
            drawing = nil
            keyboardSide = .lower
        }
    }

    @ViewBuilder
    private func editor(_ model: StitchEditorModel) -> some View {
        switch model.phase {
        case .loading:
            ProgressView("正在读取文件…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .analyzing(let value):
            ProgressView(model.isVideo ? "正在转换录屏…" : "正在寻找重叠部分…", value: value)
                .frame(maxWidth: 280)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("无法拼接", systemImage: "exclamationmark.triangle", description: Text(message))
        case .editing, .exporting:
            if let plan = model.plan, let renderer = model.previewRenderer {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        StitchCanvasView(model: model, renderer: renderer, plan: plan, cropEdge: cropEdge,
                                         drawing: drawing, detailed: $detailed, keyboardSide: $keyboardSide)
                            .padding(8)
                        Divider()
                        StitchExportBar(model: model) { onSaved(model.id) }
                    }
                    if showInspector {
                        Divider()
                        SeamInspector(model: model, cropEdge: $cropEdge, drawing: $drawing, keyboardSide: $keyboardSide)
                    }
                }
                .overlay {
                    if model.phase == .exporting {
                        ProgressView("正在生成长图…").padding(20).background(.regularMaterial, in: .rect(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private func pick(video: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = video ? [.movie] : [.image]
        panel.canChooseDirectories = !video
        panel.allowsMultipleSelection = !video
        Task {
            if await panel.begin() == .OK { importURLs(panel.urls) }
        }
    }
}
