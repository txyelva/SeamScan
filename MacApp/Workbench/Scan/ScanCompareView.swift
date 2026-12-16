import ScanSewAppCore
import ScanKit
import SwiftUI

struct ScanCompareView: View {
    enum Mode: String, CaseIterable {
        case both = "并排", original = "原图", processed = "处理后"
    }

    let page: ScanReviewModel.DraftPage
    let model: ScanReviewModel
    let mode: Mode
    let editsCrop: Bool
    @State private var originalFailed = false
    @State private var retry = 0
    @State private var original: CGImage?
    @State private var processed: CGImage?
    @State private var processing = true
    @State private var retake = false
    @State private var previewFailed = false

    var body: some View {
        HStack(spacing: 12) {
            if mode != .processed || editsCrop {
                pane("原图") {
                    if let original {
                        if editsCrop {
                            QuadEditorView(image: original, quad: model.cropGeometry(for: page).quad) {
                                _ = model.applyCrop(.init(quad: $0), toPageWithID: page.id)
                            }
                        } else {
                            image(original)
                        }
                    } else if originalFailed {
                        VStack {
                            Text("无法读取原图，请检查源文件。")
                            Button("重试") { retry += 1 }
                        }
                    } else {
                        ProgressView()
                    }
                }
            }
            if mode != .original {
                pane("处理后") {
                    ZStack {
                        if let processed { image(processed) }
                        if processing { ProgressView().controlSize(.small).padding(8).background(.regularMaterial, in: .capsule) }
                        if previewFailed { Text("无法处理该页，请检查原图或裁边。") }
                    }
                    .overlay(alignment: .bottom) {
                        if retake {
                            Text("正文可能被遮住").padding(6).background(.regularMaterial, in: .capsule)
                        }
                    }
                }
            }
        }
        .task(id: retry) {
            originalFailed = false
            let result = try? await model.fullOriginalCGImage(for: page)
            guard !Task.isCancelled else { return }
            original = result
            originalFailed = result == nil
        }
        .task(id: model.ebookKey) {
            processing = true
            retake = false
            previewFailed = false
            do {
                let result = try await model.previewCGImage(for: page, using: CoreImageEnhancer())
                try Task.checkCancellation()
                processed = result.image
                retake = result.needsRetake
            } catch {
                guard !Task.isCancelled else { return }
                processed = nil
                retake = false
                previewFailed = true
            }
            processing = false
        }
    }

    private func pane(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
    }

    private func image(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
    }
}
