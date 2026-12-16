import ScanSewAppCore
import StitchKit
import SwiftUI
import UniformTypeIdentifiers

struct ScanImportView: View {
    static let types: [UTType] = [.image, .pdf, .folder]
    let choose: () -> Void

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: SilkTheme.gap) {
                PaperStudy(subject: .scan, width: 156)
                Text("扫描纸书和文档").font(SilkTheme.heading).foregroundStyle(SilkTheme.ink)
            }
        } description: {
            Text("拖入照片、PDF 或文件夹。也可以从菜单栏使用 iPhone 拍照或扫描文稿。")
        } actions: {
            Button("选择图片、PDF 或文件夹", action: choose)
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    nonisolated static func copy(_ provider: NSItemProvider, into workspace: StitchWorkspace, index: Int) async throws -> URL {
        guard let type = provider.registeredTypeIdentifiers.compactMap(UTType.init)
            .first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) }),
            let ext = type.preferredFilenameExtension else { throw LocalDocumentImport.Issue.unreadable }
        let target = workspace.url.appending(path: "\(index).\(ext)")
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, error in
                do {
                    guard let url else { throw error ?? LocalDocumentImport.Issue.unreadable }
                    try FileManager.default.copyItem(at: url, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
